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
            ("https://example.com/openai/deployments/chat/chat/completions?api-version=2024-10-21",
             "https://example.com/openai/deployments/chat/chat/completions?api-version=2024-10-21"),
            ("https://example.com/openai/v1?api-version=preview",
             "https://example.com/openai/v1/chat/completions?api-version=preview"),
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

    @Test func allowsPrivateNetworkHTTPOnlyWhenExplicitlyEnabled() async throws {
        let config = AIConfiguration(baseURL: "http://192.168.1.40:11434/v1", model: "local-model", apiKey: "",
                                     authentication: .none, allowsInsecureHTTP: true)
        ChatEndpointURLProtocol.configure(body: completion(content: "OK"))
        _ = try await streamChat(configuration: config)
        #expect(ChatEndpointURLProtocol.capturedRequest?.url?.host == "192.168.1.40")
        let disabled = AIConfiguration(baseURL: config.baseURL, model: config.model, apiKey: "",
                                       authentication: .none)
        await #expect(throws: AIServiceError.invalidEndpoint) { try await streamChat(configuration: disabled) }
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
        #expect(json["max_tokens"] == nil)
        #expect(json["max_completion_tokens"] == nil)
        let sent = try #require(json["messages"] as? [[String: String]])
        #expect(sent.count == 4)
        #expect(sent.first?["role"] == "system")
        #expect(sent.first?["content"]?.hasPrefix("You are Mote,") == true)
        #expect(sent.first?["content"]?.contains("Your name is Mote") == true)
        #expect(Array(sent.dropFirst()) == messages.map { ["role": $0.role, "content": $0.content] })
    }

    @Test func requestSupportsAlternateAuthenticationHeadersAndTokenLimitFields() async throws {
        let apiKeyConfiguration = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "secret-key",
                                                  authentication: .apiKey,
                                                  customHeaders: ["HTTP-Referer": "https://lingobar.example", "X-Title": "LingoBar"],
                                                  maxOutputTokens: 900, tokenLimitField: .maxCompletionTokens)
        ChatEndpointURLProtocol.configure(body: completion(content: "OK"))
        _ = try await streamChat(configuration: apiKeyConfiguration)
        let request = try #require(ChatEndpointURLProtocol.capturedRequest)
        #expect(request.value(forHTTPHeaderField: "api-key") == "secret-key")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "HTTP-Referer") == "https://lingobar.example")
        #expect(request.value(forHTTPHeaderField: "X-Title") == "LingoBar")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["max_completion_tokens"] as? Int == 900)
        #expect(json["max_tokens"] == nil)
    }

    @Test(arguments: [AISystemRole.system, .developer])
    func chatAndConnectionTestShareMoteIdentity(role: AISystemRole) async throws {
        let config = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "test-key",
                                     streaming: false, systemRole: role)
        ChatEndpointURLProtocol.configure(body: completion(content: "Mote"))
        let question = [ChatMessage(role: "user", content: "你是谁")]
        _ = try await streamChat(question, configuration: config)
        let streamed = try sentMessages()
        _ = try await makeChatService().reply(to: question, configuration: config)
        let replied = try sentMessages()
        #expect(streamed == replied)
        #expect(replied.first?["role"] == role.rawValue)
        #expect(replied.first?["content"]?.hasPrefix("You are Mote,") == true)
        #expect(replied.first?["content"]?.contains("do not claim to be another assistant or a coding agent") == true)
        #expect(replied.last?["content"] == "你是谁")
    }

    private func sentMessages() throws -> [[String: String]] {
        let body = try #require(ChatEndpointURLProtocol.capturedRequest?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(json["messages"] as? [[String: String]])
    }

    @Test func requestCanDisableStreamingAndOmitSystemMessage() async throws {
        let config = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "test-key",
                                     streaming: false, systemRole: .none)
        ChatEndpointURLProtocol.configure(body: completion(content: "whole answer"))
        #expect(try await streamChat(configuration: config) == [.delta("whole answer"), .finished(reason: "stop")])
        let request = try #require(ChatEndpointURLProtocol.capturedRequest)
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["stream"] as? Bool == false)
        let messages = try #require(json["messages"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": "hello"]])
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

    @Test func chatStreamDecodesMultilineDataEventsAndSeparatesReasoningContent() async throws {
        ChatEndpointURLProtocol.configure(eventStream: """
            data: {"choices":[{"delta":{"reasoning_content":"private thought",
            data: "content":"visible answer"},"finish_reason":"stop"}]}

            data: [DONE]

            """)
        #expect(try await streamChat() == [.reasoningDelta("private thought"), .delta("visible answer"), .finished(reason: "stop")])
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
            #expect(error as? AIServiceError == .providerFailure(detail: "server_error: secret-provider-detail"))
        }
        #expect(received == [.delta("开头")])

        ChatEndpointURLProtocol.configure(eventStream: "data: {not json}\n\n")
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
        // One line longer than the limit, with no line break in sight.
        ChatEndpointURLProtocol.configure(eventStream: "data: " + String(repeating: "x", count: AIChatService.maxResponseBytes))
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
    }

    @Test func chatStreamMapsHTTPAndTransportFailures() async {
        for status in [401, 403, 429, 404, 500, 302] {
            ChatEndpointURLProtocol.configure(status: status, body: "secret-provider-detail")
            do {
                _ = try await streamChat()
                Issue.record("Expected HTTP \(status) to fail")
            } catch {
                #expect(error as? AIServiceError == .httpFailure(statusCode: status, detail: "secret-provider-detail"))
                #expect(!error.localizedDescription.contains("test-key"))
            }
        }
        ChatEndpointURLProtocol.configure(error: .timedOut)
        await #expect(throws: AIServiceError.timedOut) { try await streamChat() }
        ChatEndpointURLProtocol.configure(error: .notConnectedToInternet)
        await #expect(throws: AIServiceError.networkError) { try await streamChat() }
        ChatEndpointURLProtocol.configure(error: .cancelled)
        await #expect(throws: CancellationError.self) { try await streamChat() }
    }

    @Test func nonStreamingRequestReportsBoundedRedactedHTTPErrorDetails() async {
        let config = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "secret-key",
                                     authentication: .apiKey, customHeaders: ["X-Tenant": "tenant-secret"], streaming: false)
        ChatEndpointURLProtocol.configure(status: 400,
                                          body: #"{"error":{"code":"model_not_found","message":"missing model secret-key tenant-secret"}}"#)
        do {
            _ = try await streamChat(configuration: config)
            Issue.record("Expected the request to fail")
        } catch {
            #expect(error as? AIServiceError == .httpFailure(
                statusCode: 400,
                detail: "model_not_found: missing model [redacted] [redacted]"
            ))
            #expect(!error.localizedDescription.contains("secret-key"))
            #expect(!error.localizedDescription.contains("tenant-secret"))
        }
    }

    @Test func rejectsInvalidCustomHeadersBeforeSendingRequest() async {
        for headers in [
            ["X-Tenant": "bad\nvalue"],
            ["Authorization": "Bearer override"],
            ["bad name": "value"],
            ["X-Tenant\n": "value"],
            ["X-Tenant": "bad\u{0}value"],
        ] {
            let config = AIConfiguration(baseURL: "https://example.com/v1", model: "model", apiKey: "key", customHeaders: headers)
            await #expect(throws: AIServiceError.invalidHeader) { try await streamChat(configuration: config) }
        }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    @Test func fetchesModelsFromCompatibleEndpoint() async throws {
        let service = makeChatService()
        let config = AIConfiguration(baseURL: "https://example.com/openai/v1?api-version=preview",
                                     model: "", apiKey: "key")
        ChatEndpointURLProtocol.configure(body: #"{"data":[{"id":"model-b"},{"id":"model-a"}]}"#)
        #expect(try await service.models(configuration: config) == ["model-a", "model-b"])
        #expect(ChatEndpointURLProtocol.capturedRequest?.httpMethod == "GET")
        #expect(ChatEndpointURLProtocol.capturedRequest?.url?.path == "/openai/v1/models")
        #expect(ChatEndpointURLProtocol.capturedRequest?.url?.query == "api-version=preview")
    }

    @Test func chatRejectsOnlyEmptyOrNonUserInputAndSendsLongQuestionsIntact() async throws {
        for messages in [
            [], [ChatMessage(role: "user", content: " \n ")],
            [ChatMessage(role: "user", content: "hello"), ChatMessage(role: "assistant", content: "hi")],
        ] {
            await #expect(throws: ChatError.invalidInput) { try await streamChat(messages) }
        }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)

        let longQuestion = String(repeating: "长问题", count: 2_000)
        ChatEndpointURLProtocol.configure(body: completion(content: "OK"))
        #expect(try await streamChat([ChatMessage(role: "user", content: longQuestion)]) == [.delta("OK"), .finished(reason: "stop")])
        let body = try #require(ChatEndpointURLProtocol.capturedRequest?.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let sent = try #require(json["messages"] as? [[String: String]])
        #expect(sent.last?["content"] == longQuestion)
        #expect(AIChatService.maxResponseBytes == 8 * 1_024 * 1_024)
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
        let incomplete: [(String, ChatError)] = [
            (#"data: {"choices":[{"delta":{"content":"partial"},"finish_reason":"length"}]}"#, .outputLimit),
            (#"data: {"choices":[{"delta":{"content":"hidden"},"finish_reason":"content_filter"}]}"#, .filtered),
            (#"data: {"choices":[{"delta":{"content":" "},"finish_reason":"stop"}]}"#, .invalidResponse),
            ("data: [DONE]", .invalidResponse),
        ]
        for (events, error) in incomplete {
            ChatEndpointURLProtocol.configure(eventStream: events + "\n\n")
            await #expect(throws: error) {
                try await service.reply(to: question, configuration: configuration())
            }
        }
    }

    @Test func exactGatewayURLPreservesEscapesQueryAndTrailingSlash() async throws {
        let address = "https://gateway.example/tenant%2Fblue/invoke/?route=a%2Bb&api-version=preview"
        let config = AIConfiguration(baseURL: address, model: "m", apiKey: "", authentication: .none,
                                     customHeaders: ["Authorization": "Basic example"], useExactURL: true)
        _ = try await streamChat(configuration: config)
        #expect(ChatEndpointURLProtocol.capturedRequest?.url?.absoluteString == address)
        #expect(ChatEndpointURLProtocol.capturedRequest?.value(forHTTPHeaderField: "Authorization") == "Basic example")
        await #expect(throws: ChatError.modelsUnavailable) { try await makeChatService().models(configuration: config) }
    }

    @Test func redirectsKeepPostBodyOnlyAtTheSameOrigin() throws {
        var post = URLRequest(url: URL(string: "https://example.com/v1")!)
        post.httpMethod = "POST"
        post.httpBody = Data("question".utf8)
        post.setValue("Bearer test", forHTTPHeaderField: "Authorization")
        let next = URLRequest(url: URL(string: "https://EXAMPLE.com:443/next")!)
        for code in [307, 308] {
            let request = try #require(ChatSameOriginRedirectDelegate.redirectedRequest(original: post, proposed: next, status: code))
            #expect(request.url == next.url)
            #expect(request.httpMethod == "POST")
            #expect(request.httpBody == post.httpBody)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        }
        for code in [301, 302, 303] {
            #expect(ChatSameOriginRedirectDelegate.redirectedRequest(original: post, proposed: next, status: code) == nil)
        }
        for url in ["http://example.com/path", "https://example.com:8443/path", "https://other.example/path"] {
            #expect(ChatSameOriginRedirectDelegate.redirectedRequest(original: post, proposed: URLRequest(url: URL(string: url)!), status: 307) == nil)
        }
    }

    @Test func reasoningOnlyResponsesExplainMissingFinalAnswer() async {
        ChatEndpointURLProtocol.configure(eventStream: "\u{FEFF}data: " + #"{"choices":[{"delta":{"reasoning_content":"private"},"finish_reason":"length"}]}"# + "\r\r")
        await #expect(throws: ChatError.reasoningOnly) { try await streamChat() }
        ChatEndpointURLProtocol.configure(body: #"{"choices":[{"message":{"reasoning_content":"private"},"finish_reason":"length"}]}"#)
        await #expect(throws: ChatError.reasoningOnly) { try await streamChat() }
    }

    @Test func customHeaderValuesAreRedactedInStreamAndJSONErrors() async {
        let config = AIConfiguration(baseURL: "https://example.com", model: "m", apiKey: "sample-key",
                                     customHeaders: ["X-Tenant": "sample-tenant"])
        let error = #"{"error":{"code":403,"message":"sample-key sample-tenant"}}"#
        let expected = AIServiceError.providerFailure(detail: "403: [redacted] [redacted]")
        ChatEndpointURLProtocol.configure(eventStream: "data: " + error + "\r")
        await #expect(throws: expected) { try await streamChat(configuration: config) }
        ChatEndpointURLProtocol.configure(body: error)
        await #expect(throws: expected) { try await streamChat(configuration: config) }
    }

    @Test func acceptsResponsesLargerThanTheOld256KBLimitInBothModes() async throws {
        let answer = String(repeating: "回答", count: 60_000)
        ChatEndpointURLProtocol.configure(body: completion(content: answer))
        #expect(try await streamChat() == [.delta(answer), .finished(reason: "stop")])

        let event: [String: Any] = ["choices": [["delta": ["content": answer], "finish_reason": "stop"]]]
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
        ChatEndpointURLProtocol.configure(eventStream: "data: " + payload + "\n\n", partSize: 16_384)
        #expect(try await streamChat() == [.delta(answer), .finished(reason: "stop")])
    }

    @Test func contextWindowErrorsKeepTheFullReadableReasonWithoutCredentials() async throws {
        let reason = String(repeating: "context window details; ", count: 1_000) + "reduce the input tokens"
        #expect(reason.utf8.count > 16_384)
        let error: [String: Any] = ["error": ["code": "context_length_exceeded", "message": reason + " test-key"]]
        ChatEndpointURLProtocol.configure(status: 400, body: String(decoding: try JSONSerialization.data(withJSONObject: error), as: UTF8.self))
        do {
            _ = try await streamChat()
            Issue.record("Expected context-window failure")
        } catch {
            #expect(error.localizedDescription.contains(reason))
            #expect(error.localizedDescription.contains("context_length_exceeded"))
            #expect(!error.localizedDescription.contains("test-key"))
        }
    }

    @Test func detectsJSONAndSSEWithoutTrustingContentTypeOrRequestedMode() async throws {
        let json = "\u{FEFF} \r\n" + completion(content: "回答")
        let sse = "\u{FEFF}data: " + #"{"choices":[{"delta":{"content":"回答"},"finish_reason":"stop"}]}"# + "\r\n\r\n"
        for streaming in [true, false] {
            var config = configuration()
            config.streaming = streaming
            for type in [nil, "text/plain", "application/json", "text/event-stream"] as [String?] {
                for body in [json, sse] {
                    ChatEndpointURLProtocol.configure(body: body, contentType: type)
                    #expect(try await streamChat(configuration: config) == [.delta("回答"), .finished(reason: "stop")])
                }
            }
        }
    }

    @Test func enforcesTheExact8MBWireLimitForJSONAndSSE() async throws {
        let limit = AIChatService.maxResponseBytes
        let jsonOverhead = completion(content: "").utf8.count
        let eventPrefix = #"data: {"choices":[{"delta":{"content":""#
        let eventSuffix = #""},"finish_reason":"stop"}]}"# + "\n"
        for isSSE in [false, true] {
            let overhead = isSSE ? eventPrefix.utf8.count + eventSuffix.utf8.count : jsonOverhead
            let answer = String(repeating: "x", count: limit - overhead)
            let body = isSSE ? eventPrefix + answer + eventSuffix : completion(content: answer)
            #expect(body.utf8.count == limit)
            ChatEndpointURLProtocol.configure(body: body, contentType: isSSE ? "text/event-stream" : "application/json")
            #expect(try await streamChat() == [.delta(answer), .finished(reason: "stop")])
            let oversized = isSSE ? eventPrefix + answer + "x" + eventSuffix : completion(content: answer + "x")
            ChatEndpointURLProtocol.configure(body: oversized, contentType: isSSE ? "text/event-stream" : "application/json")
            await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
        }
    }

    @Test func eventStreamCountsKeepAlivesTowardThe8MBLimit() async {
        let comments = String(repeating: ": ping\n", count: AIChatService.maxResponseBytes / 7 + 1)
        ChatEndpointURLProtocol.configure(eventStream: comments + "data: [DONE]\n")
        await #expect(throws: ChatError.invalidResponse) { try await streamChat() }
    }

    @Test func modelsMapsFailuresThatArriveAfterTheHTTPHeaders() async {
        let cases: [(URLError.Code, any Error)] = [(.timedOut, AIServiceError.timedOut),
                                                   (.notConnectedToInternet, AIServiceError.networkError),
                                                   (.appTransportSecurityRequiresSecureConnection, AIServiceError.transportSecurity),
                                                   (.cancelled, CancellationError())]
        for (code, expected) in cases {
            ChatEndpointURLProtocol.configure(body: #"{"data":[]}"#, bodyError: code)
            do {
                _ = try await makeChatService().models(configuration: configuration())
                Issue.record("Expected the body transfer to fail")
            } catch {
                if expected is CancellationError {
                    #expect(error is CancellationError)
                } else {
                    #expect(error as? AIServiceError == expected as? AIServiceError)
                }
            }
        }
    }

    @Test func invalidLimitsExplainTheActualSettingWithoutSending() async {
        for timeout in [0, 601, .nan, .infinity] as [TimeInterval] {
            var config = configuration()
            config.timeoutInterval = timeout
            await #expect(throws: AIServiceError.invalidTimeout) { try await streamChat(configuration: config) }
            await #expect(throws: AIServiceError.invalidTimeout) { try await makeChatService().models(configuration: config) }
        }
        var config = configuration()
        config.maxOutputTokens = 0
        await #expect(throws: AIServiceError.invalidTokenLimit) { try await streamChat(configuration: config) }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    @Test func alreadyCancelledCallsDoNotStartRequestsOrReportAnEmptyAnswer() async {
        let service = makeChatService()
        let config = configuration()
        let reply = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.reply(to: [.init(role: "user", content: "hello")], configuration: config)
        }
        await #expect(throws: CancellationError.self) { try await reply.value }
        let models = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.models(configuration: config)
        }
        await #expect(throws: CancellationError.self) { try await models.value }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    @Test func cancellingAnInFlightReplyStopsTheUnderlyingTransfer() async throws {
        ChatEndpointURLProtocol.configure(body: "", contentType: "text/event-stream", waitsForCancellation: true)
        let service = makeChatService()
        let config = configuration()
        let task = Task { try await service.reply(to: [.init(role: "user", content: "hello")], configuration: config) }
        defer { task.cancel() }
        try await waitForProtocol { ChatEndpointURLProtocol.capturedRequest != nil }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await waitForProtocol { ChatEndpointURLProtocol.stoppedCount > 0 }
    }

    @Test func unsolicitedToolCallsReturnAnExplicitNoticeWithoutAdvertisingOrExecutingTools() async throws {
        let notice = String(localized: "The model requested a tool call, but tools are disabled for this profile. No tool was executed. Enable tool calls in AI settings or choose another model.")
        for wire in [toolCompletion(name: "delete_file"), #"{"choices":[{"message":{"content":null},"finish_reason":"tool_calls"}]}"#,
                     "data: " + #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"one","function":{"name":"delete_file","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"# + "\n\n"] {
            ChatEndpointURLProtocol.configure(body: wire)
            #expect(try await streamChat() == [.delta(notice), .finished(reason: "stop")])
            let body = try #require(ChatEndpointURLProtocol.capturedRequest?.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(json["tools"] == nil)
            #expect(json["tool_choice"] == nil)
        }
    }

    @Test func localClockToolClosesJSONAndFragmentedSSELoopsWithMatchingCallIDs() async throws {
        let sse = """
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-one","function":{"name":"get_current_","arguments":"{"}}]}}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"time","arguments":"}"}}]},"finish_reason":"tool_calls"}]}

        """
        for first in [toolCompletion(name: "get_current_time"), sse] {
            ChatEndpointURLProtocol.reset()
            ChatEndpointURLProtocol.configureResponses([first, completion(content: "Clock result received")])
            var config = configuration()
            config.supportsTools = true
            #expect(try await streamChat(configuration: config) == [.delta("Clock result received"), .finished(reason: "stop")])
            let requests = ChatEndpointURLProtocol.capturedRequests
            #expect(requests.count == 2)
            let requestBody = try #require(requests.last?.httpBody)
            let second = try #require(JSONSerialization.jsonObject(with: requestBody) as? [String: Any])
            let tools = try #require(second["tools"] as? [[String: Any]])
            #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "get_current_time")
            let messages = try #require(second["messages"] as? [[String: Any]])
            let assistant = messages[messages.count - 2]
            let calls = try #require(assistant["tool_calls"] as? [[String: Any]])
            #expect(assistant["role"] as? String == "assistant")
            #expect(calls.first?["id"] as? String == "call-one")
            let result = try #require(messages.last)
            #expect(result["role"] as? String == "tool")
            #expect(result["tool_call_id"] as? String == "call-one")
            let payload = try #require(result["content"] as? String)
            let time = try #require((JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: String])?["utc_time"])
            #expect((try? Date(time, strategy: .iso8601)) != nil)
        }
    }

    @Test func unsupportedToolsAndInvalidClockArgumentsAreRejectedAndLoopsAreBounded() async throws {
        var config = configuration()
        config.supportsTools = true
        for name in ["run_shell", "get_current_time"] {
            ChatEndpointURLProtocol.reset()
            ChatEndpointURLProtocol.configureResponses([toolCompletion(name: name, arguments: #"{"command":"do not execute"}"#), completion(content: "No action taken")])
            #expect(try await streamChat(configuration: config) == [.delta("No action taken"), .finished(reason: "stop")])
            let body = try #require(ChatEndpointURLProtocol.capturedRequest?.httpBody)
            let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(json["messages"] as? [[String: Any]])
            let result = try #require(messages.last?["content"] as? String)
            #expect(result.contains(name == "run_shell" ? "unsupported_tool" : "invalid_arguments"))
            #expect(!result.contains("utc_time"))
        }
        ChatEndpointURLProtocol.reset()
        ChatEndpointURLProtocol.configureResponses(Array(repeating: toolCompletion(name: "run_shell"), count: 4))
        let events = try await streamChat(configuration: config)
        #expect(events == [.delta(String(localized: "The model requested tools that could not be completed. Only the local current-time tool is available; no other action was performed.")), .finished(reason: "stop")])
        #expect(ChatEndpointURLProtocol.capturedRequests.count == 4)
    }

    @Test func disabledAttachmentCapabilitiesRejectEntireHistoryBeforeLoadingOrNetworking() async {
        for type in ChatAttachmentType.allCases {
            var config = configuration()
            config.supportsImages = false
            config.supportsFiles = false
            let stored = StoredChatAttachment(id: UUID(), conversationID: UUID(), fileName: "missing", type: type,
                fileURL: URL(fileURLWithPath: "/missing-attachment"), thumbnailURL: nil)
            let messages: [ChatMessage] = [.init(role: "user", content: "previous", attachments: [stored]), .init(role: "assistant", content: "old"), .init(role: "user", content: "next")]
            await #expect(throws: type == .image ? AIServiceError.imagesUnsupported : .filesUnsupported) {
                try await streamChat(messages, configuration: config)
            }
        }
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
    }

    private func toolCompletion(name: String, arguments: String = "{}") -> String {
        let object: [String: Any] = ["choices": [["message": ["content": NSNull(), "tool_calls": [["id": "call-one", "type": "function", "function": ["name": name, "arguments": arguments]]]], "finish_reason": "tool_calls"]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func waitForProtocol(_ predicate: @Sendable () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "URLProtocol did not reach the expected state")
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

    func makeChatService() -> AIChatService {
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
        for (line, detail) in [(#"data: {"error":{"message":"secret-provider-detail","code":500}}"#, "500: secret-provider-detail"),
                               (#"data: {"error":"quota exceeded"}"#, "quota exceeded")] {
            var decoder = ChatEventStreamDecoder()
            #expect(throws: AIServiceError.providerFailure(detail: detail), "\(line)") { try decoder.decode(line: line) }
        }
    }

    @Test func reasoningDeltasAreSeparateAndResetOnEveryDecode() throws {
        var decoder = ChatEventStreamDecoder()
        #expect(try decoder.decode(line: #"data: {"choices":[{"index":1,"delta":{"reasoning_content":"other"}},{"index":0,"delta":{"reasoning_content":"思考","content":"正文"}}]}"#) == "正文")
        #expect(decoder.lastReasoningDelta == "思考")
        #expect(!decoder.hasOnlyReasoning)
        for line in [": ping", #"data: {"choices":[{"delta":{"content":"下一段"}}]}"#] {
            _ = try decoder.decode(line: line)
            #expect(decoder.lastReasoningDelta == nil)
        }
        #expect(try decoder.decode(eventData: [#"{"choices":[{"delta":{"reasoning_content":"再想"}}]}"#]) == nil)
        #expect(decoder.lastReasoningDelta == "再想")
        #expect(try decoder.decode(eventData: []) == nil)
        #expect(decoder.lastReasoningDelta == nil)
        _ = try decoder.decode(line: "data: [DONE]")
        _ = try decoder.decode(line: #"data: {"choices":[{"delta":{"reasoning_content":"late"}}]}"#)
        #expect(decoder.lastReasoningDelta == nil)
    }

    @Test func accumulatesInterleavedToolCallFragmentsWithoutMixingThemIntoAnswerText() throws {
        var decoder = ChatEventStreamDecoder()
        #expect(try decoder.decode(line: #"data: {"choices":[{"index":1,"delta":{"tool_calls":[{"index":0,"id":"ignored"}]}},{"index":0,"delta":{"reasoning_content":"thought","tool_calls":[{"index":1,"id":"second","function":{"name":"unknown","arguments":"{"}},{"index":0,"id":"first","function":{"name":"get_","arguments":"{"}}]}}]}"#) == nil)
        #expect(try decoder.decode(line: #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"name":"current_time","arguments":"}"}},{"index":1,"function":{"arguments":"}"}}]},"finish_reason":"tool_calls"}]}"#) == nil)
        #expect(decoder.finishReason == "tool_calls")
        #expect(decoder.toolCalls == [.init(id: "first", name: "get_current_time", arguments: "{}"), .init(id: "second", name: "unknown", arguments: "{}")])
        #expect(decoder.lastReasoningDelta == nil)
        for index in [-1, 32] {
            var invalid = ChatEventStreamDecoder()
            #expect(throws: ChatError.invalidResponse) {
                try invalid.decode(line: "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":\(index)}]}}]}")
            }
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

final class ChatEndpointURLProtocol: URLProtocol, @unchecked Sendable {
    private struct Stub: Sendable {
        var status = 200
        var contentType: String? = "application/json"
        var body = #"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#
        /// Bytes per delivered part, so a streamed body can arrive in pieces.
        var partSize = Int.max
        var error: URLError.Code?
        var bodyError: URLError.Code?
        var waitsForCancellation = false
    }

    private static let requestLock = OSAllocatedUnfairLock<URLRequest?>(initialState: nil)
    private static let stubLock = OSAllocatedUnfairLock(initialState: Stub())
    private static let requestHistory = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])
    private static let responseQueue = OSAllocatedUnfairLock<[Stub]>(initialState: [])
    private static let stoppedLock = OSAllocatedUnfairLock(initialState: 0)

    static var capturedRequest: URLRequest? { requestLock.withLock { $0 } }
    static var capturedRequests: [URLRequest] { requestHistory.withLock { $0 } }
    static var stoppedCount: Int { stoppedLock.withLock { $0 } }

    static func reset() {
        requestLock.withLock { $0 = nil }
        requestHistory.withLock { $0 = [] }
        responseQueue.withLock { $0 = [] }
        stubLock.withLock { $0 = Stub() }
        stoppedLock.withLock { $0 = 0 }
    }

    static func configure(status: Int = 200, body: String, contentType: String? = "application/json",
                          bodyError: URLError.Code? = nil, waitsForCancellation: Bool = false) {
        stubLock.withLock {
            $0 = Stub(status: status, contentType: contentType, body: body,
                      bodyError: bodyError, waitsForCancellation: waitsForCancellation)
        }
    }

    /// A `text/event-stream` response delivered `partSize` bytes at a time.
    static func configure(eventStream body: String, partSize: Int = .max) {
        stubLock.withLock { $0 = Stub(contentType: "text/event-stream", body: body, partSize: partSize) }
    }

    static func configureResponses(_ bodies: [String]) {
        responseQueue.withLock { $0 = bodies.map { Stub(body: $0) } }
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
        Self.requestHistory.withLock { $0.append(capturedRequest) }
        let stub = Self.responseQueue.withLock { $0.isEmpty ? nil : $0.removeFirst() } ?? Self.stubLock.withLock { $0 }
        if let error = stub.error {
            client?.urlProtocol(self, didFailWithError: URLError(error))
            return
        }
        let headers = stub.contentType.map { ["Content-Type": $0] } ?? [:]
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if stub.waitsForCancellation { return }
        let body = Data(stub.body.utf8)
        var offset = 0
        repeat {
            let count = min(stub.partSize, body.count - offset)
            client?.urlProtocol(self, didLoad: body.subdata(in: offset..<offset + count))
            offset += count
        } while offset < body.count
        if let error = stub.bodyError {
            client?.urlProtocol(self, didFailWithError: URLError(error))
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { Self.stoppedLock.withLock { $0 += 1 } }
}
