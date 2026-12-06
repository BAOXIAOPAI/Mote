import Foundation
import Combine

struct ChatMessage: Codable, Sendable, Equatable {
    let role: String
    let content: String
    let attachments: [StoredChatAttachment]
    let reasoningContent: String

    init(role: String, content: String, attachments: [StoredChatAttachment] = [], reasoningContent: String = "") {
        self.role = role
        self.content = content
        self.attachments = attachments
        self.reasoningContent = reasoningContent
    }

    private enum CodingKeys: String, CodingKey { case role, content, attachments, reasoningContent }

    /// 旧会话只有 role/content；附件只编码本地引用，绝不编码加载后的字节。
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        role = try values.decode(String.self, forKey: .role)
        content = try values.decode(String.self, forKey: .content)
        attachments = try values.decodeIfPresent([StoredChatAttachment].self, forKey: .attachments) ?? []
        reasoningContent = try values.decodeIfPresent(String.self, forKey: .reasoningContent) ?? ""
    }
}

enum ChatError: LocalizedError, Equatable {
    case invalidInput, invalidResponse, reasoningOnly, modelsUnavailable, outputLimit, filtered
    var errorDescription: String? {
        switch self {
        case .outputLimit: String(localized: "The model reached its output limit before completing the answer.")
        case .filtered: String(localized: "The provider filtered the answer.")
        case .reasoningOnly: String(localized: "The model returned reasoning without a final answer. Check the output limit or choose another model.")
        case .modelsUnavailable: String(localized: "This endpoint has no standard models URL. Enter the model ID manually.")
        case .invalidInput: String(localized: "Enter a non-empty question.")
        case .invalidResponse: String(localized: "The AI service did not return a complete answer. Try again or check the model setting.")
        }
    }
}

/// One step of a streamed answer.
enum ChatStreamEvent: Sendable, Equatable {
    case delta(String)
    case reasoningDelta(String)
    /// The provider's `finish_reason`, such as "stop" or "length"; nil when it sent none.
    case finished(reason: String?)
}

struct ChatToolCall: Equatable, Sendable {
    var id = ""
    var name = ""
    var arguments = ""

    var jsonValue: [String: Any] {
        ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]]
    }
}

struct ChatToolCallDelta: Decodable {
    var index: Int?
    var id: String?
    var function: Function?
    struct Function: Decodable {
        var name: String?
        var arguments: String?
    }
}

struct AIChatService: Sendable {
    var session: URLSession
    private let attachmentProcessor: Result<ChatAttachmentProcessor, any Error>

    init(session: URLSession = .shared, attachmentProcessor: ChatAttachmentProcessor? = nil) {
        self.session = session
        // 保持现有非 throwing 初始化接口；存储初始化错误在真正读取附件时透出。
        self.attachmentProcessor = Result { try attachmentProcessor ?? ChatAttachmentProcessor() }
    }

    /// Extreme safety cap for one streamed or non-streamed response body.
    static let maxResponseBytes = 8 * 1_024 * 1_024
    // Context-window errors can include long token diagnostics. Apply the same
    // extreme safety cap instead of dropping every detail above 16 KB.
    static let maxErrorResponseBytes = maxResponseBytes

    private static let systemPrompt = "You are Mote, a helpful quick-answer assistant in a small macOS menu-bar window. Your name is Mote; do not claim to be another assistant or a coding agent. Respond in the user's language. Lead with the answer and be concise by default; expand when requested. Use readable short paragraphs and preserve code when useful."

    /// Streams the answer to the last user message. A successful stream ends with
    /// exactly one `.finished` event. Ending the iteration cancels the request.
    func stream(_ messages: [ChatMessage], configuration: AIConfiguration) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await send(messages, configuration: configuration, systemPrompt: Self.systemPrompt) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The complete answer, for callers that don't show progress (Test Connection).
    func reply(to messages: [ChatMessage], configuration: AIConfiguration) async throws -> String {
        let answer = try await completion(to: messages, configuration: configuration, systemPrompt: Self.systemPrompt)
        return answer.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reuse the same transport for other single-shot tasks, without injecting
    /// chat instructions or collecting reasoning. Keep the output's formatting.
    func completion(to messages: [ChatMessage], configuration: AIConfiguration, systemPrompt: String?) async throws -> String {
        var answer = ""
        var reason: String?
        try await send(messages, configuration: configuration, systemPrompt: systemPrompt) { event in
            switch event {
            case .delta(let text): answer += text
            case .reasoningDelta: break
            case .finished(let finish): reason = finish
            }
        }
        try Task.checkCancellation()
        if reason == "length" { throw ChatError.outputLimit }
        if reason == "content_filter" { throw ChatError.filtered }
        guard reason == nil || reason == "stop",
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChatError.invalidResponse }
        return answer
    }

    private func send(_ messages: [ChatMessage], configuration: AIConfiguration, systemPrompt: String?,
                      emit: (ChatStreamEvent) -> Void) async throws {
        try Task.checkCancellation()
        guard let last = messages.last, last.role == "user",
              !last.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !last.attachments.isEmpty else {
            throw ChatError.invalidInput
        }
        var request = URLRequest(url: try configuration.endpointURL())
        guard configuration.timeoutInterval >= 1, configuration.timeoutInterval <= 600 else {
            throw AIServiceError.invalidTimeout
        }
        try applyHeaders(configuration, to: &request)
        let secrets = configuration.redactedValues
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.timeoutInterval
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.streaming ? "text/event-stream, application/json" : "application/json",
                         forHTTPHeaderField: "Accept")
        var requestMessages = messages
        if let systemPrompt, configuration.systemRole != .none {
            requestMessages.insert(ChatMessage(role: configuration.systemRole.rawValue, content: systemPrompt), at: 0)
        }
        // 在创建网络任务之前加载所有轮次的引用；任一附件缺失或不安全都整次失败。
        let contents = try await requestContents(for: requestMessages, configuration: configuration)
        var body: [String: Any] = [
            "model": configuration.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "messages": zip(requestMessages, contents).map { message, content in
                ["role": message.role, "content": content.jsonValue] as [String: Any]
            },
            "stream": configuration.streaming,
        ]
        if let limit = configuration.maxOutputTokens {
            guard limit > 0 else { throw AIServiceError.invalidTokenLimit }
            body[configuration.tokenLimitField.rawValue] = limit
        }
        if configuration.supportsTools {
            body["tools"] = [["type": "function", "function": [
                "name": "get_current_time", "description": "Get the current UTC time. No side effects.",
                "parameters": ["type": "object", "properties": [:], "additionalProperties": false] as [String: Any]
            ]] as [String: Any]]
        }
        for round in 0...3 {
            try Task.checkCancellation()
            guard JSONSerialization.isValidJSONObject(body) else { throw ChatError.invalidInput }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            var finishReason: String?
            var roundAnswer = ""
            let calls = try await perform(request, secrets: secrets) { event in
                if case .finished(let reason) = event { finishReason = reason }
                else {
                    if case .delta(let text) = event { roundAnswer += text }
                    emit(event)
                }
            }
            let requestedTools = !calls.isEmpty || finishReason == "tool_calls"
            guard requestedTools, finishReason != "length", finishReason != "content_filter" else {
                emit(.finished(reason: finishReason))
                return
            }
            guard configuration.supportsTools, round < 3, !calls.isEmpty,
                  calls.allSatisfy({ !$0.id.isEmpty && !$0.name.isEmpty }),
                  Set(calls.map(\.id)).count == calls.count else {
                let notice = configuration.supportsTools
                    ? String(localized: "The model requested tools that could not be completed. Only the local current-time tool is available; no other action was performed.")
                    : String(localized: "The model requested a tool call, but tools are disabled for this profile. No tool was executed. Enable tool calls in AI settings or choose another model.")
                emit(.delta((roundAnswer.isEmpty ? "" : "\n\n") + notice))
                emit(.finished(reason: "stop"))
                return
            }
            var wireMessages = body["messages"] as? [[String: Any]] ?? []
            wireMessages.append(["role": "assistant", "content": roundAnswer, "tool_calls": calls.map(\.jsonValue)])
            for call in calls {
                let result = Self.localToolResult(call)
                wireMessages.append(["role": "tool", "tool_call_id": call.id, "content": result])
            }
            body["messages"] = wireMessages
            if !roundAnswer.isEmpty { emit(.delta("\n\n")) }
        }
    }

    static func localToolResult(_ call: ChatToolCall) -> String {
        guard call.name == "get_current_time" else { return #"{"error":"unsupported_tool","message":"Only get_current_time is available. Do not retry other tools; answer directly."}"# }
        guard let args = try? JSONSerialization.jsonObject(with: Data(call.arguments.utf8)) as? [String: Any], args.isEmpty else {
            return #"{"error":"invalid_arguments","message":"get_current_time accepts an empty object only."}"#
        }
        return #"{"utc_time":"\#(Date().ISO8601Format())"}"#
    }

    private func perform(_ request: URLRequest, secrets: [String], emit: (ChatStreamEvent) -> Void) async throws -> [ChatToolCall] {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            try Task.checkCancellation()
            // Restrict redirects to the same origin so credentials and chat context stay private.
            (bytes, response) = try await session.bytes(for: request, delegate: ChatSameOriginRedirectDelegate())
        } catch {
            throw Self.transportError(error)
        }
        // Stops the transfer when we return or throw before the body ends.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw ChatError.invalidResponse }
        do {
            try await checkStatus(http, bytes: bytes, secrets: secrets)
            return try await readResponse(from: bytes, secrets: secrets, emit: emit)
        } catch {
            throw Self.transportError(error)
        }
    }

    private enum RequestContent: Sendable {
        case text(String)
        case images(text: String, urls: [String])

        var jsonValue: Any {
            switch self {
            case .text(let text): return text
            case .images(let text, let urls):
                return [["type": "text", "text": text] as [String: Any]] + urls.map {
                    ["type": "image_url", "image_url": ["url": $0]] as [String: Any]
                }
            }
        }
    }

    private func requestContents(for messages: [ChatMessage], configuration: AIConfiguration) async throws -> [RequestContent] {
        var contents: [RequestContent] = []
        for message in messages {
            try Task.checkCancellation()
            var text = [message.content]
            var images: [String] = []
            for stored in message.attachments {
                try configuration.validateAttachment(stored.type)
                let attachment = try await attachmentProcessor.get().load(stored)
                try Task.checkCancellation()
                switch attachment {
                case .image(let image): images.append(image.dataURL)
                case .file(let file): text.append(try Self.filePrompt(file))
                }
            }
            let combined = text.filter { !$0.isEmpty }.joined(separator: "\n\n")
            contents.append(images.isEmpty ? .text(combined) : .images(text: combined, urls: images))
        }
        return contents
    }

    private static func filePrompt(_ file: ChatFileAttachment) throws -> String {
        // 文件名以 JSON 字符串转义，防止换行/控制字符注入标题；围栏比正文中的任意连续反引号长。
        let name = String(decoding: try JSONEncoder().encode(file.fileName), as: UTF8.self)
        var longest = 0
        var run = 0
        for byte in file.text.utf8 {
            run = byte == 0x60 ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "File: \(name)\n\(fence)\n\(file.text)\n\(fence)"
    }

    /// Gateways may ignore `stream`, omit Content-Type, or label SSE as JSON.
    /// Inspect the first non-whitespace byte without buffering an entire stream.
    private func readResponse(from bytes: URLSession.AsyncBytes, secrets: [String], emit: (ChatStreamEvent) -> Void) async throws -> [ChatToolCall] {
        try Task.checkCancellation()
        var iterator = bytes.makeAsyncIterator()
        var prefix = Data()
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        while let byte = try await iterator.next() {
            prefix.append(byte)
            guard prefix.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
            if prefix.count % 4_096 == 0 { try Task.checkCancellation() }
            if prefix.count <= bom.count, prefix.elementsEqual(bom.prefix(prefix.count)) { continue }
            if [9, 10, 13, 32].contains(byte) { continue }
            if byte == 123 || byte == 91 {
                let body = try await readBody(from: &iterator, prefix: prefix, limit: Self.maxResponseBytes + 1)
                guard body.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
                return try readCompletion(body, secrets: secrets, emit: emit)
            } else {
                return try await readEvents(from: &iterator, prefix: prefix, secrets: secrets, emit: emit)
            }
        }
        try Task.checkCancellation()
        throw ChatError.invalidResponse
    }

    private func readEvents(from iterator: inout URLSession.AsyncBytes.Iterator, prefix: Data,
                            secrets: [String], emit: (ChatStreamEvent) -> Void) async throws -> [ChatToolCall] {
        var decoder = ChatEventStreamDecoder(secrets: secrets)
        var line: [UInt8] = []
        var payload = ""
        var firstLine = true
        var afterCR = false
        var receivedResponseBytes = 0

        func consumePayload() throws {
            let delta = try decoder.decode(eventData: [payload])
            if let reasoning = decoder.lastReasoningDelta { emit(.reasoningDelta(reasoning)) }
            if let delta { emit(.delta(delta)) }
            payload = ""
        }

        func consumeLine() throws {
            var text = String(decoding: line, as: UTF8.self)
            line.removeAll(keepingCapacity: true)
            if firstLine {
                firstLine = false
                if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
            }
            if text.hasPrefix("data:") {
                var value = text.dropFirst(5)
                if value.first == " " { value = value.dropFirst() }
                if !payload.isEmpty { payload.append("\n") }
                payload.append(contentsOf: value)
                guard payload.utf8.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
                // Some gateways omit blank delimiters between complete JSON chunks.
                let trimmed = value.trimmingCharacters(in: .whitespaces)
                guard trimmed == "[DONE]" || (trimmed.hasSuffix("}") &&
                    (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) != nil) else { return }
            } else if !text.isEmpty {
                return
            }
            try consumePayload()
        }

        func consumeByte(_ byte: UInt8) throws -> Bool {
            receivedResponseBytes += 1
            guard receivedResponseBytes <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
            if receivedResponseBytes % 4_096 == 0 { try Task.checkCancellation() }
            if afterCR && byte == 10 { afterCR = false; return false }
            afterCR = byte == 13
            if byte == 10 || afterCR {
                try consumeLine()
                return decoder.isDone || decoder.finishReason != nil
            }
            line.append(byte)
            return false
        }

        var finished = false
        for byte in prefix {
            if try consumeByte(byte) { finished = true; break }
        }
        while !finished, let byte = try await iterator.next() {
            finished = try consumeByte(byte)
        }
        try Task.checkCancellation()
        if !line.isEmpty { try consumeLine() }
        if !payload.isEmpty { try consumePayload() }
        guard decoder.isDone || decoder.finishReason != nil else { throw ChatError.invalidResponse }
        if decoder.hasOnlyReasoning && decoder.toolCalls.isEmpty && decoder.finishReason != "tool_calls" { throw ChatError.reasoningOnly }
        emit(.finished(reason: decoder.finishReason))
        return decoder.toolCalls
    }

    private func readCompletion(_ body: Data, secrets: [String], emit: (ChatStreamEvent) -> Void) throws -> [ChatToolCall] {
        try Task.checkCancellation()
        try Self.checkProviderError(body, secrets: secrets)
        guard let completion = try? JSONDecoder().decode(Response.self, from: body),
              let choice = completion.choices.first else { throw ChatError.invalidResponse }
        if let reasoning = choice.message.reasoning_content, !reasoning.isEmpty { emit(.reasoningDelta(reasoning)) }
        if let content = choice.message.content, !content.isEmpty { emit(.delta(content)) }
        let calls = (choice.message.tool_calls ?? []).map {
            ChatToolCall(id: $0.id ?? "", name: $0.function?.name ?? "", arguments: $0.function?.arguments ?? "")
        }
        guard calls.count <= 32 else { throw ChatError.invalidResponse }
        if calls.isEmpty, choice.finish_reason != "tool_calls", (choice.message.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !(choice.message.reasoning_content ?? "").isEmpty { throw ChatError.reasoningOnly }
        emit(.finished(reason: choice.finish_reason))
        return calls
    }

    /// Performs the optional OpenAI-compatible GET /models call used by settings.
    func models(configuration: AIConfiguration) async throws -> [String] {
        try Task.checkCancellation()
        guard configuration.timeoutInterval >= 1, configuration.timeoutInterval <= 600 else {
            throw AIServiceError.invalidTimeout
        }
        guard var components = URLComponents(url: try configuration.endpointURL(requireModel: false), resolvingAgainstBaseURL: false),
              components.percentEncodedPath.hasSuffix("/chat/completions") else { throw ChatError.modelsUnavailable }
        components.percentEncodedPath = String(components.percentEncodedPath.dropLast("/chat/completions".count)) + "/models"
        guard let url = components.url else { throw AIServiceError.invalidEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = configuration.timeoutInterval
        try applyHeaders(configuration, to: &request)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request, delegate: ChatSameOriginRedirectDelegate())
        } catch {
            throw Self.transportError(error)
        }
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw ChatError.invalidResponse }
        let secrets = configuration.redactedValues
        do {
            try await checkStatus(http, bytes: bytes, secrets: secrets)
            let data = try await readBody(from: bytes, limit: Self.maxResponseBytes + 1)
            guard data.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
            try Self.checkProviderError(data, secrets: secrets)
            guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let records = document["data"] as? [[String: Any]] else { throw ChatError.invalidResponse }
            return Set(records.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }).sorted()
        } catch {
            throw Self.transportError(error)
        }
    }

    private func checkStatus(_ http: HTTPURLResponse, bytes: URLSession.AsyncBytes, secrets: [String]) async throws {
        guard !(200...299).contains(http.statusCode) else { return }
        try Task.checkCancellation()
        let data = try? await readBody(from: bytes, limit: Self.maxErrorResponseBytes + 1)
        try Task.checkCancellation()
        let detail = data.flatMap { $0.count <= Self.maxErrorResponseBytes ? Self.errorDetail(from: $0, secrets: secrets) : nil }
        throw AIServiceError.httpFailure(statusCode: http.statusCode, detail: detail)
    }

    private func applyHeaders(_ configuration: AIConfiguration, to request: inout URLRequest) throws {
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch configuration.authentication {
        case .bearer:
            if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        case .apiKey:
            if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "api-key") }
        case .none:
            break
        }
        for (name, value) in try configuration.validatedHeaders() {
            request.setValue(value, forHTTPHeaderField: name)
        }
    }

    private func readBody(from bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
        var iterator = bytes.makeAsyncIterator()
        return try await readBody(from: &iterator, prefix: Data(), limit: limit)
    }

    private func readBody(from iterator: inout URLSession.AsyncBytes.Iterator, prefix: Data, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        var body = prefix
        while body.count < limit, let byte = try await iterator.next() {
            body.append(byte)
            if body.count % 4_096 == 0 { try Task.checkCancellation() }
        }
        try Task.checkCancellation()
        return body
    }

    fileprivate static func errorDetail(from body: Data, secrets: [String]) -> String? {
        guard !body.isEmpty else { return nil }
        var detail: String?
        if let value = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
            let rawError = value["error"]
            let error = rawError as? [String: Any] ?? value
            let message = rawError as? String ?? error["message"] as? String
            let code: String?
            if let value = error["code"] as? String {
                code = value
            } else if let value = error["code"] as? NSNumber {
                code = value.stringValue
            } else {
                code = error["type"] as? String
            }
            detail = [code, message].compactMap { $0 }.joined(separator: ": ")
            if detail?.isEmpty == true { detail = nil }
        } else {
            detail = String(data: body, encoding: .utf8)
        }
        guard var detail else { return nil }
        for secret in secrets.sorted(by: { $0.count > $1.count }) where !secret.isEmpty {
            detail = detail.replacingOccurrences(of: secret, with: "[redacted]")
        }
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(detail.unicodeScalars.count)
        for scalar in detail.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) || scalar == "\n" || scalar == "\t" {
            scalars.append(scalar)
        }
        detail = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty else { return nil }
        return detail
    }

    fileprivate static func checkProviderError(_ data: Data, secrets: [String]) throws {
        if let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = document["error"], !(error is NSNull) {
            throw AIServiceError.providerFailure(detail: errorDetail(from: data, secrets: secrets))
        }
    }

    private static func transportError(_ error: Error) -> Error {
        switch error {
        case is CancellationError:
            return CancellationError()
        case let error as URLError:
            if error.code == .cancelled { return CancellationError() }
            if error.code == .appTransportSecurityRequiresSecureConnection { return AIServiceError.transportSecurity }
            if error.code == .timedOut { return AIServiceError.timedOut }
            if error.code == .notConnectedToInternet { return AIServiceError.networkError }
            return error
        default:
            return error
        }
    }

    private struct Response: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let message: Message
            let finish_reason: String?
        }
        struct Message: Decodable {
            let content: String?
            let reasoning_content: String?
            let tool_calls: [ChatToolCallDelta]?
        }
    }
}

/// 正文沿用 decode 的返回值；推理通过独立增量读取，不混入最终回答。
struct ChatEventStreamDecoder {
    private let secrets: [String]
    private(set) var isDone = false
    private(set) var finishReason: String?
    private(set) var lastReasoningDelta: String?
    private var receivedBytes = 0
    private var sawReasoning = false
    private var sawAnswer = false
    private var callsByIndex: [Int: ChatToolCall] = [:]
    var toolCalls: [ChatToolCall] { callsByIndex.keys.sorted().compactMap { callsByIndex[$0] } }
    var hasOnlyReasoning: Bool { sawReasoning && !sawAnswer }

    init(secrets: [String] = []) { self.secrets = secrets }

    /// Decodes one line, given without its line terminator, and returns the answer text it carries.
    mutating func decode(line: String) throws -> String? {
        lastReasoningDelta = nil
        // Blank lines, comments such as keep-alives, and event:/id:/retry: fields carry no text.
        guard !isDone, line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return try decode(eventData: [String(payload)])
    }

    mutating func decode(eventData dataLines: [String]) throws -> String? {
        lastReasoningDelta = nil
        guard !isDone, !dataLines.isEmpty else { return nil }
        let payload = dataLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty else { return nil }
        if payload == "[DONE]" {
            isDone = true
            return nil
        }
        let data = Data(payload.utf8)
        try AIChatService.checkProviderError(data, secrets: secrets)
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else {
            throw ChatError.invalidResponse
        }
        var text = ""
        var reasoning = ""
        for choice in chunk.choices ?? [] where (choice.index ?? 0) == 0 {
            if let reason = choice.finish_reason { finishReason = reason }
            reasoning += choice.delta?.reasoning_content ?? ""
            text += choice.delta?.content ?? ""
            for delta in choice.delta?.tool_calls ?? [] {
                let index = delta.index ?? 0
                guard (0..<32).contains(index) else { throw ChatError.invalidResponse }
                var call = callsByIndex[index] ?? ChatToolCall()
                call.id += delta.id ?? ""
                call.name += delta.function?.name ?? ""
                call.arguments += delta.function?.arguments ?? ""
                receivedBytes += (delta.id ?? "").utf8.count + (delta.function?.name ?? "").utf8.count + (delta.function?.arguments ?? "").utf8.count
                callsByIndex[index] = call
            }
        }
        receivedBytes += text.utf8.count + reasoning.utf8.count
        guard receivedBytes <= AIChatService.maxResponseBytes else { throw ChatError.invalidResponse }
        if !reasoning.isEmpty { sawReasoning = true; lastReasoningDelta = reasoning }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { sawAnswer = true }
        return text.isEmpty ? nil : text
    }

    private struct Chunk: Decodable {
        let choices: [Choice]?
    }
    private struct Choice: Decodable {
        let index: Int?
        let delta: Delta?
        let finish_reason: String?
    }
    private struct Delta: Decodable {
        let content: String?
        let reasoning_content: String?
        let tool_calls: [ChatToolCallDelta]?
    }
}

final class ChatSameOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static func redirectedRequest(original: URLRequest, proposed: URLRequest, status: Int) -> URLRequest? {
        guard let from = original.url, let to = proposed.url,
              let scheme = from.scheme?.lowercased(), scheme == to.scheme?.lowercased(),
              let host = from.host?.lowercased(), host == to.host?.lowercased(),
              to.user == nil, to.password == nil,
              (from.port ?? (scheme == "https" ? 443 : 80)) == (to.port ?? (scheme == "https" ? 443 : 80)),
              original.httpMethod == "GET" || [307, 308].contains(status) else { return nil }
        var next = original
        next.url = to
        return next
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(task.originalRequest.flatMap { Self.redirectedRequest(original: $0, proposed: request, status: response.statusCode) })
    }
}

@MainActor
final class ChatSession: ObservableObject {
    typealias Stream = @Sendable ([ChatMessage], AIConfiguration) -> AsyncThrowingStream<ChatStreamEvent, Error>

    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    private(set) var isRegenerating = false
    /// The question being answered. It shows in the transcript until the answer completes.
    @Published private(set) var pendingQuestion: String?
    @Published private(set) var pendingAttachments: [StoredChatAttachment] = []
    /// The part of the answer to `pendingQuestion` received so far.
    @Published private(set) var partialAnswer = ""
    @Published private(set) var partialReasoning = ""
    /// Shown in the status line: a failure, or a notice about the last answer.
    @Published var error: String?
    @Published var draft = ""
    /// 尚未提交的草稿附件；与已完成消息和当前请求的快照分开保存。
    @Published var attachments: [StoredChatAttachment] = []
    /// Called synchronously after a completed turn, with the configuration
    /// captured at send time even if the user switches profiles mid-request.
    var onTurnCompleted: (([ChatMessage], AIConfiguration) -> Void)?
    private var task: Task<Void, Never>?
    private var requestID = UUID()
    private let stream: Stream

    init(messages: [ChatMessage] = [], stream: @escaping Stream = { AIChatService().stream($0, configuration: $1) }) {
        self.messages = messages
        self.stream = stream
    }

    deinit { task?.cancel() }

    func send(configuration: AIConfiguration) {
        guard !isSending else { return }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty || !attachments.isEmpty else {
            error = ChatError.invalidInput.localizedDescription
            return
        }
        // 不截断上下文；附件和输入在发送时快照，失败/取消不清空草稿。
        let submitted = messages + [ChatMessage(role: "user", content: question, attachments: attachments)]
        startRequest(submitted, configuration: configuration, submittedDraft: draft)
    }

    var canRegenerate: Bool {
        !isSending && messages.count >= 2 && messages.last?.role == "assistant"
            && messages[messages.count - 2].role == "user"
    }

    /// 原回答一直留在 messages 中；只有完整获得新回答后才替换，不提交或清空未发草稿。
    func regenerate(configuration: AIConfiguration) {
        guard canRegenerate else { return }
        startRequest(Array(messages.dropLast()), configuration: configuration, submittedDraft: nil)
    }

    private func startRequest(_ submitted: [ChatMessage], configuration: AIConfiguration, submittedDraft: String?) {
        guard let question = submitted.last else { return }
        do {
            for attachment in submitted.flatMap(\.attachments) { try configuration.validateAttachment(attachment.type) }
        } catch { self.error = error.localizedDescription; return }
        let submittedAttachments = question.attachments
        requestID = UUID()
        let id = requestID
        isRegenerating = submittedDraft == nil
        isSending = true
        pendingQuestion = question.content
        pendingAttachments = submittedAttachments
        partialAnswer = ""
        partialReasoning = ""
        error = nil
        let events = stream(submitted, configuration)
        task = Task { [weak self] in
            var answer = ""
            var reasoning = ""
            var finishReason: String?
            do {
                for try await event in events {
                    try Task.checkCancellation()
                    guard let self, self.requestID == id else { return }
                    switch event {
                    case .delta(let text):
                        answer += text
                        self.partialAnswer = answer
                    case .reasoningDelta(let text):
                        reasoning += text
                        self.partialReasoning = reasoning
                    case .finished(let reason):
                        finishReason = reason
                    }
                }
                try Task.checkCancellation()
                let content = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                if finishReason == "content_filter" { throw ChatError.filtered }
                guard !content.isEmpty else {
                    throw reasoning.isEmpty ? ChatError.invalidResponse : .reasoningOnly
                }
                let notice: String?
                switch finishReason {
                case nil, "stop": notice = nil
                // The user already watched this text arrive, so keep it rather than discard it.
                case "length":
                    // 普通发送沿用保留截断回答的语义；重新生成不能用截断内容覆盖已有答案。
                    if submittedDraft == nil { throw ChatError.outputLimit }
                    notice = String(localized: "The answer reached the length limit and was cut off.")
                default: throw ChatError.invalidResponse
                }
                guard let self, !Task.isCancelled, self.requestID == id else { return }
                self.messages = submitted + [ChatMessage(role: "assistant", content: content, reasoningContent: reasoning)]
                if let submittedDraft {
                    // 也保护在请求期间新输入的草稿；重新生成完全不碰输入区。
                    if self.draft == submittedDraft { self.draft = "" }
                    if self.attachments == submittedAttachments { self.attachments = [] }
                }
                self.error = notice
                self.finishRequest()
                self.onTurnCompleted?(self.messages, configuration)
            } catch {
                guard let self, !Task.isCancelled, self.requestID == id else { return }
                self.error = error.localizedDescription
                let hasPartial = !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !reasoning.isEmpty
                let keepPartial = submittedDraft != nil && hasPartial && (finishReason == nil || error as? ChatError == .reasoningOnly)
                self.finishRequest(keepPartial: keepPartial)
            }
        }
    }

    /// Cancels the request in flight. Its partial answer is discarded and the
    /// question stays in the draft, so the user can edit and resend it.
    func stop() {
        requestID = UUID()
        task?.cancel()
        finishRequest()
    }

    func clear() {
        stop()
        messages = []
        draft = ""
        attachments = []
        error = nil
    }

    func resetForConfigurationChange() {
        // A configuration switch affects only the next request; the visible
        // transcript remains a single conversation across profiles/models.
        // An in-flight turn still belongs to the configuration captured by send.
        error = nil
    }

    func restore(messages: [ChatMessage]) {
        stop()
        self.messages = messages
        draft = ""
        attachments = []
        error = nil
    }

    private func finishRequest(keepPartial: Bool = false) {
        task = nil
        isSending = false
        isRegenerating = false
        guard !keepPartial else { return }
        pendingQuestion = nil
        pendingAttachments = []
        partialAnswer = ""
        partialReasoning = ""
    }
}
