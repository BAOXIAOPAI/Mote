import AppKit
import Foundation
import SwiftData
import Testing
@testable import LightAIBar

@Suite struct AITranslationPromptTests {
    @Test func rendersInPlaceWithoutExpandingTextTokensOrUnknownPlaceholders() throws {
        let prompt = try #require(AITranslationPrompt(template: "{{sourceLang}} → {{targetLang}}\n<source>{{text}}</source>\n{{other}}"))
        let text = "  let value = \"{{sourceLang}} {{targetLang}} {{text}}\"\n"
        #expect(prompt.render(text: text, from: .english, to: .french) == "English → French\n<source>\(text)</source>\n{{other}}")
    }

    @Test func defaultPromptAndValidation() throws {
        let prompt = AITranslationPrompt.standard
        #expect(AITranslationPrompt(template: prompt.template) == prompt)
        let rendered = prompt.render(text: "Bonjour", from: .auto, to: .english)
        #expect(rendered.hasPrefix("Translate from the automatically detected source language into English."))
        #expect(rendered.hasSuffix("\n\nBonjour"))
        for invalid in ["", "instruction only", "{{text}}", " \n{{text}}\n", "First {{text}} again {{text}}"] {
            #expect(AITranslationPrompt(template: invalid) == nil)
        }
    }
}

@Suite @MainActor struct AITranslationPreferencesTests {
    @Test func newAndLegacyEngineListsKeepAIOptIn() throws {
        let (defaults, name) = try translationDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let fresh = AppSettings(defaults: defaults)
        #expect(fresh.engineList == [.google, .apple, .ai])
        #expect(fresh.activeEngines == [.apple])
        defaults.set(["apple", "obsolete", "google", "apple"], forKey: "engineList")
        defaults.set(["google", "apple", "obsolete"], forKey: "enabledEngines")
        let upgrade = AppSettings(defaults: defaults)
        #expect(upgrade.engineList == [.apple, .google, .ai])
        #expect(upgrade.activeEngines == [.apple, .google])
        #expect(!upgrade.isEnabled(.ai))

        upgrade.toggleEngine(.ai)
        upgrade.moveEngine(from: 2, to: 0)
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.engineList == [.ai, .apple, .google])
        #expect(reloaded.activeEngines == reloaded.engineList)
    }

    @Test func followsChatOrPinsAnotherProfileWithItsOwnCredentialsAndTimeout() throws {
        let (defaults, name) = try translationDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        let ai = AISettings(defaults: defaults, keychain: TranslationTestCredentials())
        let chat = ai.activeProfileID
        try ai.save(configuration: .init(baseURL: "https://example.com/v1", model: "chat", apiKey: "chat-key"), apiKeyUpdate: "chat-key")
        let pinned = ai.addProfile(name: "Translation")
        try ai.save(configuration: .init(baseURL: "https://example.com/other", model: "translate", apiKey: "translation-key",
                                         customHeaders: ["X-Route": "translation"], timeoutInterval: 75), apiKeyUpdate: "translation-key")
        ai.activateProfile(chat)

        #expect(settings.aiTranslationProfileID == nil)
        #expect(try ai.configuration(profileID: settings.aiTranslationProfileID).model == "chat")
        settings.aiTranslationProfileID = pinned
        let custom = try #require(AITranslationPrompt(template: "To {{targetLang}}: {{text}}"))
        settings.aiTranslationPrompt = custom
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.aiTranslationPrompt == custom)
        let config = try ai.configuration(profileID: reloaded.aiTranslationProfileID)
        #expect(config.profileID == pinned)
        #expect(config.model == "translate")
        #expect(config.apiKey == "translation-key")
        #expect(config.customHeaders == ["X-Route": "translation"])
        #expect(config.timeoutInterval == 75)
        let pinnedSnapshot = AITranslationEngine.ProfileSnapshot(settings: ai, pinnedID: pinned)
        #expect(try AITranslationEngine(settings: ai, profile: pinnedSnapshot, prompt: custom).timeout == .seconds(75))
        #expect(ai.activeProfileID == chat)
        #expect(try ai.configuration().apiKey == "chat-key")
        let followSnapshot = AITranslationEngine.ProfileSnapshot(settings: ai, pinnedID: nil)
        ai.activateProfile(pinned)
        #expect(try ai.configuration(profileID: nil).model == "translate")
        #expect(try followSnapshot.resolve(in: ai).model == "chat")
        try ai.save(configuration: .init(baseURL: "https://changed.example.com", model: "translate", apiKey: "new-key"), apiKeyUpdate: "new-key")
        #expect(throws: AITranslationError.profileChanged) { try pinnedSnapshot.resolve(in: ai) }

        try ai.deleteProfile(pinned)
        #expect(throws: AITranslationError.profileUnavailable) { try pinnedSnapshot.resolve(in: ai) }
        reloaded.aiTranslationProfileID = nil
        reloaded.aiTranslationPrompt = .standard
        #expect(AppSettings(defaults: defaults).aiTranslationPrompt == .standard)
        #expect(try ai.configuration(profileID: AppSettings(defaults: defaults).aiTranslationProfileID).model == "chat")
    }

}

@MainActor
extension ChatConversationTests {
    @Test func replayAITranslationRestoresTextAndSourceEvenWhenTheEngineIsDisabled() throws {
        let (defaults, name) = try translationDefaults()
        let oldEnvironment = SharedEnvironment.shared
        defer {
            SharedEnvironment.shared = oldEnvironment
            defaults.removePersistentDomain(forName: name)
        }
        let state = AppState()
        let settings = AppSettings(defaults: defaults)
        let container = try ModelContainer(for: TranslationRecord.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        SharedEnvironment.shared = SharedEnvironment(appState: state, translationManager: TranslationManager(),
                                                     appSettings: settings, modelContainer: container)
        let record = TranslationRecord(sourceText: "Hello", targetText: "Bonjour", sourceLanguage: .english,
                                       targetLanguage: .french, engineType: .ai)
        container.mainContext.insert(record)
        try container.mainContext.save()
        let restored = try #require(container.mainContext.fetch(FetchDescriptor<TranslationRecord>()).first)
        #expect(restored.engineType == "ai")
        #expect(!settings.isEnabled(.ai))
        HistoryViewController().restoreTranslation(restored)
        #expect(state.isReplayingContent)
        #expect(state.inputText == "Hello")
        #expect(state.outputText == "Bonjour")
        #expect(state.sourceLanguage == .english)
        #expect(state.targetLanguage == .french)
        #expect(state.activeTab == .translate)
        #expect(state.currentEngineType.iconName == "sparkles")
        let tag = EngineTagView()
        tag.configure(state.currentEngineType)
        #expect(tag.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "AI" })
    }
}

// Share the serialized URLProtocol fixture with the quick-chat transport tests.
extension AIChatServiceTests {
    @Test func translationJSONUsesExactLANURLAndDeveloperRoleAndKeepsFormatting() async throws {
        let text = "    let name = \"Acme\"\n    // Bonjour"
        ChatEndpointURLProtocol.configure(body: #"{"choices":[{"message":{"content":"    let name = \"Acme\"\n    // Hello\n","reasoning_content":"private"},"finish_reason":"stop"}]}"#)
        let configuration = AIConfiguration(baseURL: "http://192.168.1.40/translate?version=1", model: "fast", apiKey: "key",
                                            authentication: .apiKey, customHeaders: ["X-Route": "local"], allowsInsecureHTTP: true,
                                            streaming: false, systemRole: .developer, useExactURL: true, timeoutInterval: 90)
        let engine = try AITranslationEngine(configuration: configuration, service: makeChatService())
        let result = try await engine.translate(text: text, from: .french, to: .english)
        #expect(result.translatedText == "    let name = \"Acme\"\n    // Hello")
        #expect(result.engineType == .ai)
        let request = try #require(ChatEndpointURLProtocol.capturedRequest)
        #expect(request.url?.absoluteString == configuration.baseURL)
        #expect(request.value(forHTTPHeaderField: "api-key") == "key")
        #expect(request.value(forHTTPHeaderField: "X-Route") == "local")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.timeoutInterval == 90)
        let body = try translationBody(request)
        #expect(body["stream"] as? Bool == false)
        #expect(body["model"] as? String == "fast")
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages.map { $0["role"] } == ["developer", "user"])
        #expect(messages.first?["content"]?.hasPrefix("You are a translation engine.") == true)
        #expect(messages.first?["content"]?.contains(text) == false)
        #expect(messages.last?["content"]?.hasPrefix("Translate from French into English.") == true)
        #expect(messages.last?["content"]?.hasSuffix("\n\n" + text) == true)
    }

    @Test func translationSSEIgnoresReasoningAndCleansWrappers() async throws {
        ChatEndpointURLProtocol.configure(eventStream: """
        data: {"choices":[{"delta":{"reasoning_content":"private chain of thought"}}]}

        data: {"choices":[{"delta":{"content":"<think>more private</think>\\n以下是译文：\\n“Bonjour, "}}]}

        data: {"choices":[{"delta":{"content":"Acme !”\\n\\nTranslator’s note: Acme is a name."},"finish_reason":"stop"}]}

        """, partSize: 3)
        let engine = try AITranslationEngine(configuration: .init(baseURL: "https://example.com", model: "stream", apiKey: "key"),
                                             service: makeChatService())
        #expect(try await engine.translate(text: "Hello, Acme!", from: .english, to: .french).translatedText == "Bonjour, Acme !")
        let request = try #require(ChatEndpointURLProtocol.capturedRequest)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer key")
        #expect(request.url?.path == "/v1/chat/completions")
        #expect(try translationBody(request)["stream"] as? Bool == true)
    }

    @Test func translationWithoutSystemRoleKeepsOriginalQuotesAndLegitimateHeadings() async throws {
        let configuration = AIConfiguration(baseURL: "http://localhost:1234/v1", model: "local", apiKey: "", authentication: .none,
                                            streaming: false, systemRole: .none)
        let prompt = try #require(AITranslationPrompt(template: "{{sourceLang}} / {{targetLang}}: {{text}}"))
        let engine = try AITranslationEngine(configuration: configuration, prompt: prompt, service: makeChatService())
        for (source, answer) in [("“Hello”", "« Bonjour »"), ("Translation: Hello", "Translation: Bonjour")] {
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": answer]]]])
            ChatEndpointURLProtocol.configure(body: String(decoding: data, as: UTF8.self))
            #expect(try await engine.translate(text: source, from: .english, to: .french).translatedText == answer)
            let request = try #require(ChatEndpointURLProtocol.capturedRequest)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(try translationBody(request)["messages"] as? [[String: String]] == [
                ["role": "user", "content": "English / French: \(source)"]
            ])
        }
    }

    @Test func translationRejectsReasoningOnlyEmptyAndTruncatedAnswers() async throws {
        let engine = try AITranslationEngine(configuration: .init(baseURL: "https://example.com", model: "model", apiKey: "key"),
                                             service: makeChatService())
        for (body, error) in [
            (#"{"choices":[{"message":{"content":null,"reasoning_content":"private"}}]}"#, ChatError.reasoningOnly),
            (#"{"choices":[{"message":{"content":"<think>not an answer</think>"}}]}"#, .invalidResponse),
            (#"{"choices":[{"message":{"content":"<think>incomplete"}}]}"#, .reasoningOnly),
            (#"{"choices":[{"message":{"content":"partial"},"finish_reason":"length"}]}"#, .outputLimit),
        ] {
            ChatEndpointURLProtocol.configure(body: body)
            await #expect(throws: error) { try await engine.translate(text: "Hello", from: .english, to: .french) }
        }
    }

    @Test @MainActor func unconfiguredAIAndHTTPFailureFallThroughInOrder() async throws {
        let (defaults, name) = try translationDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AISettings(defaults: defaults, keychain: TranslationTestCredentials())
        var order: [TranslationEngineType] = []
        func attempt(_ type: TranslationEngineType) throws -> (any TranslationEngineProtocol, String, Duration) {
            order.append(type)
            if type == .ai {
                let profile = AITranslationEngine.ProfileSnapshot(settings: settings, pinnedID: nil)
                let engine = try AITranslationEngine(settings: settings, profile: profile, prompt: .standard, service: makeChatService())
                return (engine, "Hello", engine.timeout)
            }
            return (TranslationEngineStub(engineType: type), "Hello", .seconds(5))
        }
        let list: [TranslationEngineType] = [.ai, .google, .apple]
        let unconfigured = try await TranslationManager.firstSuccessfulTranslation(through: list, from: .english, to: .french, attempt: attempt)
        #expect(order == [.ai, .google])
        #expect(unconfigured.engineType == .google)
        #expect(ChatEndpointURLProtocol.capturedRequest == nil)
        await #expect(throws: TranslationError.engineError(AIServiceError.missingConfiguration.localizedMessage)) {
            try await TranslationManager.firstSuccessfulTranslation(through: [.ai], from: .english, to: .french, attempt: attempt)
        }

        try settings.save(configuration: .init(baseURL: "https://example.com", model: "model", apiKey: "key"), apiKeyUpdate: "key")
        ChatEndpointURLProtocol.configure(status: 429, body: #"{"error":"provider text"}"#)
        order = []
        let limited = try await TranslationManager.firstSuccessfulTranslation(through: list, from: .english, to: .french, attempt: attempt)
        #expect(order == [.ai, .google])
        #expect(limited.engineType == .google)
        #expect(ChatEndpointURLProtocol.capturedRequest != nil)
        await #expect(throws: TranslationError.engineError(AIServiceError.httpFailure(statusCode: 429, detail: nil).localizedMessage)) {
            try await TranslationManager.firstSuccessfulTranslation(through: [.ai], from: .english, to: .french, attempt: attempt)
        }
        order = []
        _ = try await TranslationManager.firstSuccessfulTranslation(through: [.google, .ai], from: .english, to: .french, attempt: attempt)
        #expect(order == [.google])
    }

    @Test @MainActor func aiDeadlineFallsBackAndUserCancellationStopsTheRequestWithoutFallback() async throws {
        let config = AIConfiguration(baseURL: "https://example.com", model: "model", apiKey: "key", timeoutInterval: 70)
        let engine = try AITranslationEngine(configuration: config, service: makeChatService())
        ChatEndpointURLProtocol.configure(body: "", contentType: "text/event-stream", waitsForCancellation: true)
        let result = try await TranslationManager.firstSuccessfulTranslation(through: [.ai, .google], from: .english, to: .french) { type in
            if type == .ai { return (engine, "Hello", .milliseconds(150)) }
            return (TranslationEngineStub(engineType: type), "Hello", .seconds(5))
        }
        #expect(result.engineType == .google)

        ChatEndpointURLProtocol.reset()
        ChatEndpointURLProtocol.configure(body: "", contentType: "text/event-stream", waitsForCancellation: true)
        let task = Task {
            try await TranslationManager.firstSuccessfulTranslation(through: [.ai, .google], from: .english, to: .french) { type in
                #expect(type == .ai, "Cancellation must not try the next provider")
                return (engine, "Hello", engine.timeout)
            }
        }
        defer { task.cancel() }
        try await waitForProtocol { ChatEndpointURLProtocol.capturedRequest != nil }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        try await waitForProtocol { ChatEndpointURLProtocol.stoppedCount > 0 }
    }

    private func translationBody(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

private struct TranslationEngineStub: TranslationEngineProtocol {
    let engineType: TranslationEngineType

    func translate(text: String, from source: SupportedLanguage, to target: SupportedLanguage) async throws -> TranslationResult {
        TranslationResult(translatedText: "Bonjour", detectedSourceLanguage: source, engineType: engineType)
    }
}

private func translationDefaults() throws -> (UserDefaults, String) {
    let name = "AITranslationTests.\(UUID().uuidString)"
    return (try #require(UserDefaults(suiteName: name)), name)
}

@MainActor
private final class TranslationTestCredentials: AICredentialStore {
    private var values: [String: String] = [:]
    func readAPIKey(account: String) throws -> String? { values[account] }
    func storeAPIKey(_ value: String, account: String) throws { values[account] = value }
    func deleteAPIKey(account: String) throws { values.removeValue(forKey: account) }
}
