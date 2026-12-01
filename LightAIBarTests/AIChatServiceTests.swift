import Foundation
import os
import Testing
@testable import LightAIBar

@Suite(.serialized)
struct AIChatServiceTests {
    init() {
        ChatEndpointURLProtocol.reset()
    }

    @Test func endpointAcceptsBaseAndCompleteURLs() throws {
        let pairs = [
            ("https://example.com", "https://example.com/v1/chat/completions"),
            ("https://example.com/v1", "https://example.com/v1/chat/completions"),
            ("https://example.com/api/chat/completions", "https://example.com/api/chat/completions"),
            ("https://example.com/api/chat/completions/", "https://example.com/api/chat/completions"),
        ]
        for (base, expected) in pairs {
            #expect(try configuration(baseURL: base).endpointURL().absoluteString == expected)
        }
    }

    @Test func rejectsUnsafeURLsBeforeSendingInput() async {
        let invalidURLs = [
            "http://example.com/v1", "ftp://example.com/v1", "file:///tmp/api",
            "https://user:password@example.com/v1", "https://example.com/v1?key=secret",
            "https://example.com/v1#fragment", "http://localhost.example.com/v1",
        ]
        for url in invalidURLs {
            await #expect(throws: AIServiceError.invalidEndpoint) {
                try await streamChat(configuration: configuration(baseURL: url))
            }
        }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    @Test func allowsKeylessLoopbackAndDoesNotSendAuthorizationHeader() async throws {
        ChatEndpointURLProtocol.configure(body: completion(content: "OK"))
        for address in ["http://localhost:11434/v1", "http://127.0.0.1:1234/v1", "http://[::1]:1234/v1"] {
            let config = AIConfiguration(baseURL: address, model: "local-model", apiKey: "")
            _ = try await streamChat(configuration: config)
            #expect(ChatEndpointURLProtocol.capturedRequest?.value(forHTTPHeaderField: "Authorization") == nil)
        }
    }

    @Test func requiresRemoteKeyButAllowsSavingConfigurationAfterKeyRemoval() throws {
        let config = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "")
        #expect(throws: AIServiceError.missingConfiguration) { try config.endpointURL() }
        #expect(try config.endpointURL(requireAPIKey: false).path == "/v1/chat/completions")
    }

    @Test func requiresModelAndRejectsMultilineKeys() {
        let invalidConfigurations = [
            AIConfiguration(baseURL: "https://example.com", model: " ", apiKey: "key"),
            AIConfiguration(baseURL: "", model: "model", apiKey: "key"),
            AIConfiguration(baseURL: "https://example.com", model: "model", apiKey: "key\nheader"),
        ]
        for config in invalidConfigurations {
            #expect(throws: AIServiceError.missingConfiguration) { try config.endpointURL() }
        }
    }

    @Test func chatStreamsConversationAnswerAcrossSplitParts() async throws {
        // Five-byte parts end in the middle of lines and of multi-byte characters.
        ChatEndpointURLProtocol.configure(eventStream: """
            data: {"choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}

            : keep-alive

            data: {"choices":[{"index":0,"delta":{"content":"可以，"},"finish_reason":null}]}

            data: {"choices":[{"index":0,"delta":{"content":"继续追问。"},"finish_reason":null}]}

            data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}

            data: [DONE]

            """, partSize: 5)
        let messages = [ChatMessage(role: "user", content: "什么是缓存？"),
                        ChatMessage(role: "assistant", content: "复用之前的结果。"),
                        ChatMessage(role: "user", content: "举例")]
        #expect(try await streamChat(messages) == [.delta("可以，"), .delta("继续追问。"), .finished(reason: "stop")])
        let request = try #require(ChatEndpointURLProtocol.capturedRequest)
        #expect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream, application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["model"] as? String == "test-model")
        #expect(json["stream"] as? Bool == true)
        #expect(json["max_tokens"] as? Int == 2_048)
        let sent = try #require(json["messages"] as? [[String: String]])
        #expect(sent.count == 4)
        #expect(sent.first?["role"] == "system")
        #expect(Array(sent.dropFirst()) == messages.map { ["role": $0.role, "content": $0.content] })
    }

    @Test func chatStreamHandlesCRLFAndUnterminatedLastLine() async throws {
        ChatEndpointURLProtocol.configure(eventStream: "event: message\r\nid: 1\r\nretry: 3000\r\n"
            + #"data:{"choices":[{"delta":{"content":"OK"}}]}"# + "\r\n\r\ndata: [DONE]")
        #expect(try await streamChat() == [.delta("OK"), .finished(reason: nil)])
    }

    @Test func chatStreamReadsAdjacentDataLinesAndStopsAtDone() async throws {
        ChatEndpointURLProtocol.configure(eventStream: """
            data: {"choices":[{"delta":{"content":"第一行"}}]}
            data: {"choices":[{"delta":{"content":"\\n第二行"},"finish_reason":"stop"}]}
            data: {"choices":[],"usage":{"completion_tokens":8}}
            data: [DONE]
            data: {invalid trailing data}
            """)
        #expect(try await streamChat() == [.delta("第一行"), .delta("\n第二行"), .finished(reason: "stop")])
    }

    @Test func chatStreamThatStopsBeforeDoneOrFinishReasonIsRejected() async throws {
        ChatEndpointURLProtocol.configure(eventStream: #"data: {"choices":[{"delta":{"content":"半句"}}]}"# + "\n\n")
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
        // A finish reason alone completes the answer.
        ChatEndpointURLProtocol.configure(eventStream: #"data: {"choices":[{"delta":{"content":"完"},"finish_reason":"stop"}]}"# + "\n\n")
        #expect(try await streamChat() == [.delta("完"), .finished(reason: "stop")])
    }

    @Test func chatStreamReadsOneJSONBodyWhenServerIgnoresStreaming() async throws {
        ChatEndpointURLProtocol.configure(body: completion(content: "整段回答"))
        #expect(try await streamChat() == [.delta("整段回答"), .finished(reason: "stop")])
        ChatEndpointURLProtocol.configure(body: completion(content: "被截断", finishReason: "length"))
        #expect(try await streamChat() == [.delta("被截断"), .finished(reason: "length")])
        for body in ["{\"choices\":[]}", "not JSON", String(repeating: " ", count: AIChatService.maxResponseBytes + 1)] {
            ChatEndpointURLProtocol.configure(body: body)
            await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
        }
    }

    @Test func chatStreamRejectsMalformedErrorAndOversizedEvents() async throws {
        // A provider error after part of the answer ends the stream without showing its text.
        ChatEndpointURLProtocol.configure(eventStream: """
            data: {"choices":[{"delta":{"content":"开头"}}]}

            data: {"error":{"message":"secret-provider-detail","type":"server_error"}}

            """)
        var received: [ChatStreamEvent] = []
        do {
            for try await event in makeChatService().stream([ChatMessage(role: "user", content: "hello")], configuration: configuration()) {
                received.append(event)
            }
            Issue.record("Expected the provider error to end the stream")
        } catch {
            #expect(error as? AIServiceError == .serverError)
        }
        #expect(received == [.delta("开头")])

        ChatEndpointURLProtocol.configure(eventStream: "data: {not json}\n\n")
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
        // One line longer than the limit, with no line break in sight.
        ChatEndpointURLProtocol.configure(eventStream: "data: " + String(repeating: "x", count: AIChatService.maxResponseBytes))
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
    }

    @Test func chatStreamMapsHTTPAndTransportFailures() async {
        for (status, expected) in [(401, AIServiceError.unauthorized), (403, .unauthorized), (429, .rateLimited), (500, .serverError), (302, .serverError)] {
            ChatEndpointURLProtocol.configure(status: status, body: "secret-provider-detail")
            await #expect(throws: expected) { try await streamChat() }
            #expect(!expected.localizedDescription.contains("secret-provider-detail"))
        }
        ChatEndpointURLProtocol.configure(error: .timedOut)
        await #expect(throws: AIServiceError.timedOut) { try await streamChat() }
        ChatEndpointURLProtocol.configure(error: .notConnectedToInternet)
        await #expect(throws: AIServiceError.networkError) { try await streamChat() }
        ChatEndpointURLProtocol.configure(error: .cancelled)
        await #expect(throws: CancellationError.self) { try await streamChat() }
    }

    @Test func chatRejectsEmptyOversizedOrNonUserInputWithoutSendingRequest() async {
        let inputs: [[ChatMessage]] = [
            [], [ChatMessage(role: "user", content: " \n ")],
            [ChatMessage(role: "user", content: String(repeating: "问", count: 4_001))],
            [ChatMessage(role: "user", content: "hello"), ChatMessage(role: "assistant", content: "hi")],
        ]
        for messages in inputs {
            await #expect(throws: ChatError.invalidInput) { try await streamChat(messages) }
        }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    /// `reply` backs Test Connection: it joins the streamed text and accepts only a complete answer.
    @Test func chatReplyJoinsStreamAndRejectsTruncatedOrEmptyAnswers() async throws {
        let service = makeChatService()
        let question = [ChatMessage(role: "user", content: "Reply with OK.")]
        ChatEndpointURLProtocol.configure(eventStream: """
            data: {"choices":[{"delta":{"content":" O"}}]}

            data: {"choices":[{"delta":{"content":"K\\n"},"finish_reason":"stop"}]}

            data: [DONE]

            """)
        #expect(try await service.reply(to: question, configuration: configuration()) == "OK")
        for events in [
            #"data: {"choices":[{"delta":{"content":"partial"},"finish_reason":"length"}]}"#,
            #"data: {"choices":[{"delta":{"content":"hidden"},"finish_reason":"content_filter"}]}"#,
            #"data: {"choices":[{"delta":{"content":" "},"finish_reason":"stop"}]}"#,
            "data: [DONE]",
        ] {
            ChatEndpointURLProtocol.configure(eventStream: events + "\n\n")
            await #expect(throws: ChatError.invalidResponse) {
                try await service.reply(to: question, configuration: configuration())
            }
        }
    }

    private func streamChat(
        _ messages: [ChatMessage] = [ChatMessage(role: "user", content: "hello")],
        configuration: AIConfiguration? = nil
    ) async throws -> [ChatStreamEvent] {
        var events: [ChatStreamEvent] = []
        for try await event in makeChatService().stream(messages, configuration: configuration ?? self.configuration()) {
            events.append(event)
        }
        return events
    }

    private func makeChatService() -> AIChatService {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ChatEndpointURLProtocol.self]
        return AIChatService(session: URLSession(configuration: config))
    }

    private func configuration(baseURL: String = "https://example.com/v1") -> AIConfiguration {
        AIConfiguration(baseURL: baseURL, model: "test-model", apiKey: "test-key")
    }

    private func completion(content: String, finishReason: String = "stop") -> String {
        let object: [String: Any] = ["choices": [["message": ["content": content], "finish_reason": finishReason]]]
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }
}

/// Line-by-line parsing of the Chat Completions event stream, without a network.
@Suite struct ChatEventStreamDecoderTests {
    @Test func skipsLinesThatCarryNoAnswerText() throws {
        var decoder = ChatEventStreamDecoder()
        for line in [
            "", ": keep-alive", "event: message", "id: 7", "retry: 1000", "data:", "data:   ",
            #"data: {"choices":[{"index":0,"delta":{"role":"assistant"}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":""}}]}"#,
            #"data: {"choices":[],"usage":{"prompt_tokens":9,"completion_tokens":12}}"#,
            #"data: {"id":"chunk-without-choices"}"#,
        ] {
            #expect(try decoder.decode(line: line) == nil, "\(line)")
        }
        #expect(!decoder.isDone)
        #expect(decoder.finishReason == nil)
    }

    @Test func returnsDeltaTextWithOrWithoutSpaceAfterField() throws {
        var decoder = ChatEventStreamDecoder()
        #expect(try decoder.decode(line: #"data: {"choices":[{"index":0,"delta":{"content":"Hello"}}]}"#) == "Hello")
        #expect(try decoder.decode(line: #"data:{"choices":[{"delta":{"content":"，世界"}}]}"#) == "，世界")
        #expect(try decoder.decode(line: #"data:  {"choices":[{"delta":{"content":"\n```swift\nlet x = 1\n```"}}]}"#)
            == "\n```swift\nlet x = 1\n```")
        #expect(decoder.finishReason == nil)
    }

    @Test func usesOnlyTheFirstChoice() throws {
        var decoder = ChatEventStreamDecoder()
        let line = #"data: {"choices":[{"index":1,"delta":{"content":"other"},"finish_reason":"length"},{"index":0,"delta":{"content":"main"}}]}"#
        #expect(try decoder.decode(line: line) == "main")
        #expect(decoder.finishReason == nil)
    }

    @Test func recordsFinishReasonAndIgnoresEverythingAfterDone() throws {
        var decoder = ChatEventStreamDecoder()
        #expect(try decoder.decode(line: #"data: {"choices":[{"delta":{"content":"end"},"finish_reason":"length"}]}"#) == "end")
        #expect(decoder.finishReason == "length")
        #expect(!decoder.isDone)
        #expect(try decoder.decode(line: "data: [DONE]") == nil)
        #expect(decoder.isDone)
        #expect(try decoder.decode(line: #"data: {"choices":[{"delta":{"content":"late"}}]}"#) == nil)
        #expect(try decoder.decode(line: "data: {not json") == nil)
    }

    @Test func rejectsMalformedChunksAndProviderErrors() {
        for line in ["data: {not json", "data: [1, 2]", #"data: "text""#, "data: [DONE] extra"] {
            var decoder = ChatEventStreamDecoder()
            #expect(throws: ChatError.invalidResponse, "\(line)") { try decoder.decode(line: line) }
        }
        for line in [#"data: {"error":{"message":"secret-provider-detail","code":500}}"#,
                     #"data: {"error":"quota exceeded"}"#] {
            var decoder = ChatEventStreamDecoder()
            #expect(throws: AIServiceError.serverError, "\(line)") { try decoder.decode(line: line) }
        }
    }

    @Test func countsAnswerLimitInUTF8BytesAcrossChunks() throws {
        var decoder = ChatEventStreamDecoder()
        // Each “回答” is six UTF-8 bytes but only two Swift Characters.
        let word = "回答"
        let limit = AIChatService.maxResponseBytes
        let piece = String(repeating: word, count: limit / (2 * word.utf8.count))
        let line = #"data: {"choices":[{"delta":{"content":"\#(piece)"}}]}"#
        for _ in 0..<2 { #expect(try decoder.decode(line: line) == piece) }
        let lastByte = #"data: {"choices":[{"delta":{"content":"!"}}]}"#
        for _ in 0..<(limit - 2 * piece.utf8.count) {
            #expect(try decoder.decode(line: lastByte) == "!")
        }
        #expect(throws: ChatError.invalidResponse) { try decoder.decode(line: lastByte) }
    }
}

private final class ChatEndpointURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Stub: Sendable {
        var status = 200
        var contentType = "application/json"
        var body = #"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#
        /// Bytes per delivered part, so a streamed body can arrive in pieces.
        var partSize = Int.max
        var error: URLError.Code?
    }

    private static let requestLock = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
    private static let stubLock = OSAllocatedUnfairLock(initialState: Stub())

    static var capturedRequest: URLRequest? { requestLock.withLock { $0 } }

    static func reset() {
        requestLock.withLock { $0 = nil }
        stubLock.withLock { $0 = Stub() }
    }

    static func configure(status: Int = 200, body: String) {
        stubLock.withLock { $0 = Stub(status: status, body: body) }
    }

    /// A `text/event-stream` response delivered `partSize` bytes at a time.
    static func configure(eventStream body: String, partSize: Int = .max) {
        stubLock.withLock { $0 = Stub(contentType: "text/event-stream", body: body, partSize: partSize) }
    }

    static func configure(error: URLError.Code) {
        stubLock.withLock { $0 = Stub(error: error) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = captured.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 1_024)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        let capturedRequest = captured
        Self.requestLock.withLock { $0 = capturedRequest }
        let stub = Self.stubLock.withLock { $0 }
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": stub.contentType]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let body = Data(stub.body.utf8)
        var offset = 0
        repeat {
            let count = min(stub.partSize, body.count - offset)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<offset + count))
            offset += count
        } while offset < body.count
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
