import Foundation
import Combine

struct ChatMessage: Codable, Sendable, Equatable {
    let role: String
    let content: String
}

enum ChatError: LocalizedError, Equatable {
    case invalidInput, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidInput: String(localized: "Enter a question of up to 4,000 characters.")
        case .invalidResponse: String(localized: "The AI service did not return a complete answer. Try again or check the model setting.")
        }
    }
}

/// One step of a streamed answer.
enum ChatStreamEvent: Sendable, Equatable {
    case delta(String)
    /// The provider's `finish_reason`, such as "stop" or "length"; nil when it sent none.
    case finished(reason: String?)
}

struct AIChatService: Sendable {
    var session: URLSession = .shared

    /// Upper bound for one answer, one raw event line, and a non-streamed response body.
    static let maxResponseBytes = 262_144

    private static let systemPrompt = "You are a helpful quick-answer assistant in a small macOS menu-bar window. Respond in the user's language. Lead with the answer and be concise by default; expand when requested. Use readable short paragraphs and preserve code when useful."

    /// Streams the answer to the last user message. A successful stream ends with
    /// exactly one `.finished` event. Ending the iteration cancels the request.
    func stream(_ messages: [ChatMessage], configuration: AIConfiguration) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await send(messages, configuration: configuration) { continuation.yield($0) }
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
        var answer = ""
        var reason: String?
        for try await event in stream(messages, configuration: configuration) {
            switch event {
            case .delta(let text): answer += text
            case .finished(let finish): reason = finish
            }
        }
        let content = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, reason == nil || reason == "stop" else { throw ChatError.invalidResponse }
        return content
    }

    private func send(_ messages: [ChatMessage], configuration: AIConfiguration,
                      emit: (ChatStreamEvent) -> Void) async throws {
        guard let last = messages.last, last.role == "user",
              !last.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              last.content.count <= 4_000 else { throw ChatError.invalidInput }
        var request = URLRequest(url: try configuration.endpointURL())
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let system = ChatMessage(role: "system", content: Self.systemPrompt)
        request.httpBody = try JSONEncoder().encode(Request(
            model: configuration.model.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: [system] + messages
        ))

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            // Avoid forwarding the API key or the conversation to a redirected endpoint.
            (bytes, response) = try await session.bytes(for: request, delegate: ChatNoRedirectDelegate())
        } catch {
            throw Self.transportError(error)
        }
        // Stops the transfer when we return or throw before the body ends.
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw ChatError.invalidResponse }
        switch http.statusCode {
        case 200...299: break
        case 401, 403: throw AIServiceError.unauthorized
        case 429: throw AIServiceError.rateLimited
        default: throw AIServiceError.serverError
        }
        let contentType = http.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        do {
            if contentType.contains("json") {
                // Some compatible servers ignore `stream` and send one JSON body.
                try await readCompletion(from: bytes, emit: emit)
            } else {
                try await readEvents(from: bytes, emit: emit)
            }
        } catch {
            throw Self.transportError(error)
        }
    }

    private func readEvents(from bytes: URLSession.AsyncBytes, emit: (ChatStreamEvent) -> Void) async throws {
        var decoder = ChatEventStreamDecoder()
        var line: [UInt8] = []
        for try await byte in bytes {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                guard line.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
                continue
            }
            if let text = try decoder.decode(line: Self.text(of: line)) { emit(.delta(text)) }
            line.removeAll(keepingCapacity: true)
            if decoder.isDone { break }
        }
        if !line.isEmpty, let text = try decoder.decode(line: Self.text(of: line)) { emit(.delta(text)) }
        // A stream that stops before "[DONE]" or a finish reason was cut off.
        guard decoder.isDone || decoder.finishReason != nil else { throw ChatError.invalidResponse }
        emit(.finished(reason: decoder.finishReason))
    }

    private func readCompletion(from bytes: URLSession.AsyncBytes, emit: (ChatStreamEvent) -> Void) async throws {
        var body = Data()
        for try await byte in bytes {
            body.append(byte)
            guard body.count <= Self.maxResponseBytes else { throw ChatError.invalidResponse }
        }
        guard let completion = try? JSONDecoder().decode(Response.self, from: body),
              let choice = completion.choices.first else { throw ChatError.invalidResponse }
        if let content = choice.message.content, !content.isEmpty { emit(.delta(content)) }
        emit(.finished(reason: choice.finish_reason))
    }

    /// A line without its terminator. Splitting on "\n" never cuts a UTF-8 sequence.
    private static func text(of line: [UInt8]) -> String {
        let end = line.last == UInt8(ascii: "\r") ? line.count - 1 : line.count
        return String(decoding: line[..<end], as: UTF8.self)
    }

    private static func transportError(_ error: Error) -> Error {
        switch error {
        case is CancellationError:
            return CancellationError()
        case let error as URLError:
            if error.code == .cancelled { return CancellationError() }
            return error.code == .timedOut ? AIServiceError.timedOut : AIServiceError.networkError
        default:
            return error
        }
    }

    private struct Request: Encodable {
        let model: String
        let messages: [ChatMessage]
        let stream = true
        let max_tokens = 2_048
    }
    private struct Response: Decodable {
        let choices: [Choice]
        struct Choice: Decodable {
            let message: Message
            let finish_reason: String?
        }
        struct Message: Decodable { let content: String? }
    }
}

/// Decodes the lines of an OpenAI-compatible Chat Completions event stream
/// (`stream: true`) into answer text.
///
/// These servers put each JSON chunk on a single `data:` line, so every such
/// line is decoded on its own. That also tolerates servers that leave out the
/// blank line the event-stream format puts between events.
struct ChatEventStreamDecoder {
    private(set) var isDone = false
    private(set) var finishReason: String?
    private var receivedBytes = 0

    /// Decodes one line, given without its line terminator, and returns the answer text it carries.
    mutating func decode(line: String) throws -> String? {
        // Blank lines, comments such as keep-alives, and event:/id:/retry: fields carry no text.
        guard !isDone, line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty { return nil }
        if payload == "[DONE]" {
            isDone = true
            return nil
        }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: Data(payload.utf8)) else {
            throw ChatError.invalidResponse
        }
        if chunk.error != nil { throw AIServiceError.serverError }
        var text = ""
        for choice in chunk.choices ?? [] where (choice.index ?? 0) == 0 {
            if let reason = choice.finish_reason { finishReason = reason }
            text += choice.delta?.content ?? ""
        }
        receivedBytes += text.utf8.count
        guard receivedBytes <= AIChatService.maxResponseBytes else { throw ChatError.invalidResponse }
        return text.isEmpty ? nil : text
    }

    private struct Chunk: Decodable {
        let choices: [Choice]?
        let error: ProviderError?
    }
    private struct Choice: Decodable {
        let index: Int?
        let delta: Delta?
        let finish_reason: String?
    }
    private struct Delta: Decodable { let content: String? }
    /// Matches any value: the provider's error text is never shown to the user.
    private struct ProviderError: Decodable {}
}

private final class ChatNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class ChatSession: ObservableObject {
    typealias Stream = @Sendable ([ChatMessage], AIConfiguration) -> AsyncThrowingStream<ChatStreamEvent, Error>

    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var isSending = false
    /// The question being answered. It shows in the transcript until the answer completes.
    @Published private(set) var pendingQuestion: String?
    /// The part of the answer to `pendingQuestion` received so far.
    @Published private(set) var partialAnswer = ""
    /// Shown in the status line: a failure, or a notice about the last answer.
    @Published var error: String?
    @Published var draft = ""
    private var task: Task<Void, Never>?
    private var requestID = UUID()
    private let stream: Stream

    init(stream: @escaping Stream = { AIChatService().stream($0, configuration: $1) }) {
        self.stream = stream
    }

    func send(configuration: AIConfiguration) {
        guard !isSending else { return }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 4_000 else {
            error = ChatError.invalidInput.localizedDescription
            return
        }
        // Keep complete user/assistant pairs within a bounded context.
        var context = Array(messages.suffix(12))
        while context.reduce(question.count, { $0 + $1.content.count }) > 24_000 && context.count >= 2 {
            context.removeFirst(2)
        }
        context.append(ChatMessage(role: "user", content: question))
        let submitted = context
        requestID = UUID()
        let id = requestID
        isSending = true
        pendingQuestion = question
        partialAnswer = ""
        error = nil
        let events = stream(submitted, configuration)
        task = Task { [weak self] in
            var answer = ""
            var finishReason: String?
            do {
                for try await event in events {
                    switch event {
                    case .delta(let text):
                        answer += text
                        guard let self, self.requestID == id else { return }
                        self.partialAnswer = answer
                    case .finished(let reason):
                        finishReason = reason
                    }
                }
                let content = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { throw ChatError.invalidResponse }
                let notice: String?
                switch finishReason {
                case nil, "stop": notice = nil
                // The user already watched this text arrive, so keep it rather than discard it.
                case "length": notice = String(localized: "The answer reached the length limit and was cut off.")
                default: throw ChatError.invalidResponse
                }
                guard let self, !Task.isCancelled, self.requestID == id else { return }
                self.messages = submitted + [ChatMessage(role: "assistant", content: content)]
                self.draft = ""
                self.error = notice
                self.finishRequest()
            } catch {
                guard let self, !Task.isCancelled, self.requestID == id else { return }
                self.error = error.localizedDescription
                self.finishRequest()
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
        error = nil
    }

    private func finishRequest() {
        task = nil
        isSending = false
        pendingQuestion = nil
        partialAnswer = ""
    }
}
