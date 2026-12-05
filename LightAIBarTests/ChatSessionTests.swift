import AppKit
import Foundation
import os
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
            ([.delta("hidden"), .finished(reason: "content_filter")], nil, ChatError.filtered.localizedDescription),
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
            let interrupted = failure as? AIServiceError == .networkError
            #expect(session.pendingQuestion == (interrupted ? "retry me" : nil))
            #expect(session.partialAnswer == (interrupted ? "一半" : ""))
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

    @Test func contextKeepsEveryRoundAndLongQuestionIntact() async throws {
        let questionPrefix = String(repeating: "上下文", count: 2_000)
        let session = ChatSession { messages, _ in
            let index = (messages.count - 1) / 2
            #expect(messages.count == index * 2 + 1)
            #expect(messages.first?.content == questionPrefix + "0")
            for round in 0...index {
                #expect(messages[round * 2] == ChatMessage(role: "user", content: questionPrefix + "\(round)"))
                if round < index {
                    #expect(messages[round * 2 + 1] == ChatMessage(role: "assistant", content: "answer"))
                }
            }
            return chatAnswer([.delta("answer"), .finished(reason: "stop")])
        }
        for index in 0..<10 {
            session.draft = questionPrefix + "\(index)"
            session.send(configuration: config)
            try await settle(session)
        }
        #expect(session.messages.count == 20)
        #expect(session.messages.reduce(0) { $0 + $1.content.count } > 24_000)
        #expect(session.error == nil)
    }

    @Test func configurationChangeKeepsHistoryAndDraft() async throws {
        let session = ChatSession { messages, _ in
            chatAnswer([.delta("answer"), .finished(reason: "stop")])
        }
        session.draft = "first"
        session.send(configuration: config)
        try await settle(session)
        session.draft = "unsent question"
        session.resetForConfigurationChange()
        #expect(session.messages == [.init(role: "user", content: "first"), .init(role: "assistant", content: "answer")])
        #expect(session.draft == "unsent question")
        #expect(session.error == nil)
        #expect(!session.isSending)
    }

    @Test func switchingProfilesAndModelsKeepsFullContext() async throws {
        var first = config
        first.profileID = UUID()
        var second = AIConfiguration(baseURL: "https://other.example.com/v1", model: "second-model", apiKey: "other-key")
        second.profileID = UUID()
        let secondProfileID = second.profileID
        let session = ChatSession { messages, configuration in
            if messages.count == 1 {
                #expect(configuration.model == "test")
            } else {
                #expect(configuration.model == "second-model")
                #expect(configuration.profileID == secondProfileID)
                #expect(messages == [.init(role: "user", content: "first question"),
                                     .init(role: "assistant", content: "answer"),
                                     .init(role: "user", content: "second question")])
            }
            return chatAnswer([.delta("answer"), .finished(reason: "stop")])
        }
        session.draft = "first question"
        session.send(configuration: first)
        try await settle(session)
        session.draft = "second question"
        session.send(configuration: second)
        try await settle(session)
        #expect(session.messages.count == 4)
        #expect(session.messages.first?.content == "first question")
    }

    @Test func restoringConversationCancelsAnInFlightReplyAndContinuesItsContext() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { messages, _ in
            if messages.last?.content == "abandoned" { return events }
            #expect(messages == [.init(role: "user", content: "saved question"),
                                 .init(role: "assistant", content: "saved answer"),
                                 .init(role: "user", content: "follow-up")])
            return chatAnswer([.delta("next answer"), .finished(reason: "stop")])
        }
        session.draft = "abandoned"
        session.send(configuration: config)
        let saved: [ChatMessage] = [.init(role: "user", content: "saved question"), .init(role: "assistant", content: "saved answer")]
        session.restore(messages: saved)
        continuation.yield(.delta("late"))
        continuation.finish()
        #expect(!session.isSending)
        #expect(session.messages == saved)
        #expect(session.draft.isEmpty)
        session.draft = "follow-up"
        session.send(configuration: config)
        try await settle(session)
        #expect(session.messages.count == 4)
        #expect(session.messages.last?.content == "next answer")
    }

    @Test func switchingConfigurationDuringAReplyKeepsItsCapturedProfileAndPersistsOnce() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let firstID = UUID()
        let secondID = UUID()
        var first = config
        first.profileID = firstID
        var second = AIConfiguration(baseURL: "https://second.example/v1", model: "second", apiKey: "second")
        second.profileID = secondID
        let session = ChatSession { messages, configuration in
            if configuration.profileID == firstID { return events }
            #expect(configuration.profileID == secondID)
            #expect(messages == [.init(role: "user", content: "first"),
                                 .init(role: "assistant", content: "完整回答"),
                                 .init(role: "user", content: "follow-up")])
            return chatAnswer([.delta("next"), .finished(reason: "stop")])
        }
        var completions: [AIConfiguration] = []
        session.onTurnCompleted = { messages, configuration in
            #expect(messages.last?.role == "assistant")
            completions.append(configuration)
        }
        session.draft = "first"
        session.send(configuration: first)
        continuation.yield(.delta("完整"))
        try await waitFor { session.partialAnswer == "完整" }
        session.resetForConfigurationChange()
        #expect(session.isSending)
        #expect(session.partialAnswer == "完整")
        continuation.yield(.delta("回答"))
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        try await settle(session)
        #expect(completions.map(\.profileID) == [firstID])
        session.draft = "follow-up"
        session.send(configuration: second)
        try await settle(session)
        #expect(completions.map(\.profileID) == [firstID, secondID])
        #expect(session.messages.count == 4)
    }

    @Test func releasingASessionCancelsItsAnswerStream() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let terminated = OSAllocatedUnfairLock(initialState: false)
        continuation.onTermination = { _ in terminated.withLock { $0 = true } }
        var session: ChatSession? = ChatSession { _, _ in events }
        session?.draft = "question"
        session?.send(configuration: config)
        // Let the consumer suspend inside next() before removing its last owner.
        await Task.yield()
        session = nil
        try await waitFor { terminated.withLock { $0 } }
    }

    @Test func cancelledOrFailedTurnsNeverInvokeThePersistenceCallback() async throws {
        let (events, continuation) = AsyncThrowingStream<ChatStreamEvent, Error>.makeStream()
        let session = ChatSession { _, _ in events }
        var completions = 0
        session.onTurnCompleted = { _, _ in completions += 1 }
        session.draft = "question"
        session.send(configuration: config)
        continuation.yield(.delta("partial"))
        try await waitFor { session.partialAnswer == "partial" }
        session.stop()
        continuation.yield(.finished(reason: "stop"))
        continuation.finish()
        await Task.yield()
        #expect(completions == 0)
        #expect(session.messages.isEmpty)
        #expect(session.draft == "question")

        let failed = ChatSession { _, _ in chatAnswer([.delta("partial")], error: AIServiceError.networkError) }
        failed.onTurnCompleted = { _, _ in completions += 1 }
        failed.draft = "question"
        failed.send(configuration: config)
        try await settle(failed)
        #expect(completions == 0)
    }

    private func settle(_ session: ChatSession) async throws {
        try await waitFor { !session.isSending }
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(predicate(), "Chat did not reach the expected state")
    }
}

/// An answer stream that yields `events`, then ends with `error` if one is given.
private func chatAnswer(_ events: [ChatStreamEvent], error: (any Error)? = nil) -> AsyncThrowingStream<ChatStreamEvent, Error> {
    AsyncThrowingStream { continuation in
        for event in events { continuation.yield(event) }
        continuation.finish(throwing: error)
    }
}

@Suite(.serialized)
@MainActor
struct AISettingsProfileTests {
    @Test func migratesTheExistingSingleConfigurationAndCreatesIndependentProfiles() {
        let domain = "AISettingsProfileTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        defaults.set("https://api.example.com/v1", forKey: "aiNaming.baseURL")
        defaults.set("existing-model", forKey: "aiNaming.model")
        let settings = AISettings(defaults: defaults, keychain: MemoryCredentials())
        defer { defaults.removePersistentDomain(forName: domain) }

        #expect(settings.profiles.count == 1)
        let existingProfileID = settings.activeProfileID
        #expect(settings.baseURL == "https://api.example.com/v1")
        #expect(settings.model == "existing-model")

        let newProfileID = settings.addProfile(name: "Local")
        #expect(settings.activeProfileID == newProfileID)
        #expect(settings.profiles.count == 2)
        settings.activateProfile(existingProfileID)
        #expect(settings.activeProfileID == existingProfileID)
        #expect(settings.profiles.first(where: { $0.id == newProfileID })?.name == "Local")
    }
    @Test func oldProfileJSONKeepsIDsCredentialsAndDefaultsWhileNewCapabilitiesRoundTrip() throws {
        let domain = "AISettingsProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let keychain = MemoryCredentials()
        let settings = AISettings(defaults: defaults, keychain: keychain)
        try settings.save(configuration: AIConfiguration(baseURL: "https://example.com/v1", model: "original", apiKey: "secret"), apiKeyUpdate: "secret")
        let originalID = settings.activeProfileID
        let secondID = settings.addProfile(name: "Second")
        try settings.save(configuration: AIConfiguration(baseURL: "https://second.example/v1", model: "second", apiKey: "second-secret"), apiKeyUpdate: "second-secret")
        settings.activateProfile(originalID)
        let storedProfiles = try #require(defaults.data(forKey: "aiNaming.profiles"))
        var old = try #require(JSONSerialization.jsonObject(with: storedProfiles) as? [[String: Any]])
        for index in old.indices {
            for key in ["reasoningDisplayMode", "supportsImages", "supportsFiles", "supportsTools"] { old[index][key] = nil }
        }
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: "aiNaming.profiles")
        let originalCredentials = keychain.items
        keychain.reads = []
        let migrated = AISettings(defaults: defaults, keychain: keychain)
        #expect(keychain.reads.isEmpty)
        #expect(migrated.profiles.map(\.id) == [originalID, secondID])
        #expect(migrated.activeProfileID == originalID)
        #expect(migrated.model == "original")
        var config = try migrated.configuration()
        #expect(config.reasoningDisplayMode == .collapsed)
        #expect(config.supportsImages && config.supportsFiles && !config.supportsTools)
        #expect(config.apiKey == "secret")
        for mode in AIReasoningDisplayMode.allCases {
            config.reasoningDisplayMode = mode
            config.supportsImages = false
            config.supportsFiles = false
            config.supportsTools = true
            try migrated.save(configuration: config, apiKeyUpdate: nil)
            let restored = AISettings(defaults: defaults, keychain: keychain)
            let actual = try restored.configuration()
            #expect(actual.reasoningDisplayMode == mode)
            #expect(!actual.supportsImages && !actual.supportsFiles && actual.supportsTools)
            #expect(actual.apiKey == "secret")
            #expect(try restored.configuration(profileID: secondID).supportsImages)
            #expect(try restored.configuration(profileID: secondID).apiKey == "second-secret")
        }
        #expect(Set(keychain.items.keys) == Set(originalCredentials.keys))
        for account in originalCredentials.keys {
            let before = try #require(originalCredentials[account])
            let after = try #require(keychain.items[account])
            let oldValues = try JSONDecoder().decode(AISettings.Credentials.self,
                from: Data(before.dropFirst(AISettings.Credentials.prefix.count).utf8))
            let newValues = try JSONDecoder().decode(AISettings.Credentials.self,
                from: Data(after.dropFirst(AISettings.Credentials.prefix.count).utf8))
            #expect(oldValues.key == newValues.key)
            #expect(oldValues.headers == newValues.headers)
        }
    }

    @Test func legacyKeyAndHeadersAreBoundToProfileAndOriginAcrossRelaunch() throws {
        let domain = "AISettingsProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let origin = "https://first.example/v1"
        defaults.set(origin, forKey: "aiNaming.baseURL")
        defaults.set("m", forKey: "aiNaming.model")
        let keychain = MemoryCredentials()
        keychain.items["ai-naming-api-key"] = "legacy-secret"
        let settings = AISettings(defaults: defaults, keychain: keychain)
        let originalID = settings.activeProfileID
        let secondURL = "https://second.example/v1"
        #expect(try settings.credentials(for: secondURL).key.isEmpty)
        #expect(try settings.configuration().apiKey == "legacy-secret")
        let edited = AIConfiguration(baseURL: secondURL, model: "m2", apiKey: "new-secret",
                                     customHeaders: ["X-Tenant": "header-secret"], useExactURL: true)
        try settings.save(configuration: edited, apiKeyUpdate: "new-secret")
        #expect(keychain.items["ai-naming-api-key"] == nil)
        #expect(try settings.credentials(for: origin).key == "legacy-secret")
        #expect(try settings.credentials(for: origin).headers.isEmpty)
        let persisted = try #require(defaults.data(forKey: "aiNaming.profiles"))
        #expect(!String(decoding: persisted, as: UTF8.self).contains("secret"))
        let secondID = settings.addProfile(name: "Separate account")
        #expect(try settings.credentials(for: secondURL).key.isEmpty)
        #expect(try settings.credentials(for: secondURL).headers.isEmpty)
        let restored = AISettings(defaults: defaults, keychain: keychain)
        #expect(restored.activeProfileID == secondID)
        restored.activateProfile(originalID)
        #expect(try restored.credentials(for: "https://second.example:443/another-path").headers == edited.customHeaders)
        #expect(try restored.configuration().useExactURL)
        #expect(try restored.configuration().apiKey == "new-secret")
        try restored.deleteActiveProfile()
        #expect(keychain.items.isEmpty)
        #expect(restored.activeProfileID == secondID)
    }

    @Test func legacyHeadersSurviveRelaunchAndMoveWithTheirOriginalCredential() throws {
        for hasLegacyKey in [false, true] {
            let domain = "AISettingsProfileTests.\(UUID())"
            let defaults = UserDefaults(suiteName: domain)!
            defer { defaults.removePersistentDomain(forName: domain) }
            let origin = "https://legacy.example/v1"
            let headers = ["Authorization": "Bearer header-secret", "X-Tenant": "tenant-secret"]
            defaults.set(origin, forKey: "aiNaming.baseURL")
            defaults.set("legacy-model", forKey: "aiNaming.model")
            defaults.set("none", forKey: "aiNaming.authentication")
            defaults.set("Authorization: Bearer header-secret\nX-Tenant: tenant-secret", forKey: "aiNaming.customHeaders")
            let keychain = MemoryCredentials()
            if hasLegacyKey { keychain.items["ai-naming-api-key"] = "legacy-key" }
            let initial = AISettings(defaults: defaults, keychain: keychain)
            let restored = AISettings(defaults: defaults, keychain: keychain)
            #expect(initial.activeProfileID == restored.activeProfileID)
            #expect(keychain.reads.isEmpty)
            #expect(try restored.configuration().customHeaders == headers)
            let edited = AIConfiguration(baseURL: "https://new.example/v1", model: "new-model", apiKey: "",
                                         authentication: .none, customHeaders: ["X-New": "new-secret"])
            try restored.save(configuration: edited, apiKeyUpdate: "")
            let relaunched = AISettings(defaults: defaults, keychain: keychain)
            #expect(try relaunched.credentials(for: origin).headers == headers)
            #expect(try relaunched.credentials(for: origin).key == (hasLegacyKey ? "legacy-key" : ""))
            #expect(try relaunched.configuration().customHeaders == edited.customHeaders)
            let persisted = try #require(defaults.data(forKey: "aiNaming.profiles"))
            #expect(!String(decoding: persisted, as: UTF8.self).contains("secret"))
            // Keep old preference names and origin-specific account names compatible.
            #expect(defaults.string(forKey: "aiNaming.baseURL") == origin)
            #expect(defaults.string(forKey: "aiNaming.model") == "legacy-model")
        }
    }

    @Test func failedSaveKeepsMigratedLegacyCredentialsUsableAcrossRelaunch() throws {
        let domain = "AISettingsProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("https://old.example/v1", forKey: "aiNaming.baseURL")
        defaults.set("old-model", forKey: "aiNaming.model")
        defaults.set("X-Tenant: old-header", forKey: "aiNaming.customHeaders")
        let keychain = MemoryCredentials()
        keychain.items["ai-naming-api-key"] = "old-key"
        let settings = AISettings(defaults: defaults, keychain: keychain)
        let newAccount = "ai-naming-api-key@\(settings.activeProfileID.uuidString):https://new.example"
        keychain.failedWrites.insert(newAccount)
        let edited = AIConfiguration(baseURL: "https://new.example/v1", model: "new-model", apiKey: "new-key")
        #expect(throws: AISettingsError.self) {
            try settings.save(configuration: edited, apiKeyUpdate: "new-key")
        }
        let restored = AISettings(defaults: defaults, keychain: keychain)
        #expect(restored.baseURL == "https://old.example/v1")
        #expect(try restored.configuration().apiKey == "old-key")
        #expect(try restored.configuration().customHeaders == ["X-Tenant": "old-header"])
        keychain.failedWrites.remove(newAccount)
        try restored.save(configuration: edited, apiKeyUpdate: "new-key")
        #expect(try restored.configuration().apiKey == "new-key")
    }

    @Test func originLookupTrimsPastedWhitespaceAndExplicitUpdateCanReplaceCorruptCredentials() throws {
        let domain = "AISettingsProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let keychain = MemoryCredentials()
        let settings = AISettings(defaults: defaults, keychain: keychain)
        let config = AIConfiguration(baseURL: "https://example.com/v1", model: "m", apiKey: "key")
        try settings.save(configuration: config, apiKeyUpdate: "key")
        #expect(try settings.credentials(for: " \nhttps://EXAMPLE.com:443/other \t").key == "key")
        let account = "ai-naming-api-key@\(settings.activeProfileID.uuidString):https://example.com"
        keychain.items[account] = AISettings.Credentials.prefix + "{broken"
        // 模拟下次运行读取损坏数据，不让本次运行的健康缓存遮蔽测试。
        let restored = AISettings(defaults: defaults, keychain: keychain)
        #expect(throws: DecodingError.self) { try restored.configuration() }
        try restored.save(configuration: config, apiKeyUpdate: "replacement")
        #expect(try restored.configuration().apiKey == "replacement")
        try restored.save(configuration: config, apiKeyUpdate: nil)
        #expect(try restored.configuration().apiKey == "replacement")
        try restored.save(configuration: config, apiKeyUpdate: "")
        #expect(try restored.credentials(for: config.baseURL).key.isEmpty)
    }

    @Test func validatesTheActualKeyUpdateAndReportsSpecificLimitErrorsBeforeWriting() throws {
        let domain = "AISettingsProfileTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let keychain = MemoryCredentials()
        let settings = AISettings(defaults: defaults, keychain: keychain)
        var config = AIConfiguration(baseURL: "https://example.com/v1", model: "m", apiKey: "safe")
        #expect(throws: AIServiceError.missingConfiguration) {
            try settings.save(configuration: config, apiKeyUpdate: "bad\nkey")
        }
        config.timeoutInterval = 601
        #expect(throws: AIServiceError.invalidTimeout) { try settings.save(configuration: config, apiKeyUpdate: "safe") }
        config.timeoutInterval = 120
        config.maxOutputTokens = 0
        #expect(throws: AIServiceError.invalidTokenLimit) { try settings.save(configuration: config, apiKeyUpdate: "safe") }
        #expect(keychain.items.isEmpty)
        #expect(keychain.reads.isEmpty)
        #expect(settings.baseURL.isEmpty)
    }

    @Test func settingsWindowCanSaveAPresetThroughTheVisibleControls() throws {
        _ = NSApplication.shared
        let domain = "AISettingsUITests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AISettings(defaults: defaults, keychain: MemoryCredentials())
        let controller = AISettingsViewController(settings: settings)
        let view = controller.view
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap { descendants($0) }
        }
        let fields = descendants(view)
        let preset = try #require(fields.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains("Ollama") })
        preset.selectItem(withTitle: "Ollama")
        _ = preset.sendAction(preset.action, to: preset.target)
        let model = try #require(fields.compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == String(localized: "Model ID or deployment name")
        })
        model.stringValue = "installed-model"
        let reasoning = try #require(fields.compactMap { $0 as? NSPopUpButton }.first { $0.itemTitles.contains(String(localized: "Hide reasoning")) })
        reasoning.selectItem(at: 2)
        _ = reasoning.sendAction(reasoning.action, to: reasoning.target)
        for title in [String(localized: "Supports image input"), String(localized: "Supports file attachments"), String(localized: "Supports tool calls")] {
            let control = try #require(fields.compactMap { $0 as? NSButton }.first { $0.title == title })
            control.performClick(nil)
        }
        let save = try #require(fields.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        save.performClick(nil)
        let config = try settings.configuration()
        #expect(config.model == "installed-model")
        #expect(config.reasoningDisplayMode == .shown)
        #expect(!config.supportsImages && !config.supportsFiles && config.supportsTools)
        #expect(config.authentication == .none)
        #expect(try config.endpointURL().absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    @Test func settingsWindowKeepsDraftAndCredentialOwnershipWhenChatSwitchesProfiles() throws {
        _ = NSApplication.shared
        let replacements: [String?] = [nil, "replacement-a"]
        for replacement in replacements {
            let domain = "AISettingsUITests.\(UUID())"
            let defaults = UserDefaults(suiteName: domain)!
            defer { defaults.removePersistentDomain(forName: domain) }
            let settings = AISettings(defaults: defaults, keychain: MemoryCredentials())
            let address = "https://shared.example/v1"
            let firstID = settings.activeProfileID
            try settings.save(configuration: AIConfiguration(baseURL: address, model: "model-a", apiKey: "key-a",
                                                             customHeaders: ["X-Tenant": "tenant-a"]), apiKeyUpdate: "key-a")
            let secondID = settings.addProfile(name: "Second")
            try settings.save(configuration: AIConfiguration(baseURL: address, model: "model-b", apiKey: "key-b",
                                                             customHeaders: ["X-Tenant": "tenant-b"]), apiKeyUpdate: "key-b")
            settings.activateProfile(firstID)
            let controller = AISettingsViewController(settings: settings)
            let controls = descendants(controller.view)
            let model = try #require(controls.compactMap { $0 as? NSTextField }.first {
                $0.placeholderString == String(localized: "Model ID or deployment name")
            })
            let profiles = try #require(controls.compactMap { $0 as? NSPopUpButton }.first {
                $0.itemArray.contains { ($0.representedObject as? String) == firstID.uuidString }
            })
            let headers = try #require(controls.compactMap { $0 as? NSTextView }.first)
            let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })

            // A clean editor follows an external selection, including its headers.
            settings.activateProfile(secondID)
            #expect(model.stringValue == "model-b")
            #expect(headers.string == "X-Tenant: tenant-b")
            #expect(profiles.selectedItem?.representedObject as? String == secondID.uuidString)
            settings.activateProfile(firstID)
            #expect(model.stringValue == "model-a")

            model.stringValue = "draft-a"
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: model))
            headers.string = "X-Tenant: draft-tenant-a"
            controller.textDidChange(Notification(name: NSText.didChangeNotification, object: headers))
            if let replacement {
                let key = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
                key.stringValue = replacement
                controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
            }
            settings.activateProfile(secondID)
            #expect(model.stringValue == "draft-a")
            #expect(headers.string == "X-Tenant: draft-tenant-a")
            #expect(profiles.selectedItem?.representedObject as? String == firstID.uuidString)
            save.performClick(nil)

            #expect(settings.activeProfileID == secondID)
            #expect(settings.model == "model-b")
            #expect(try settings.configuration().apiKey == "key-b")
            #expect(try settings.configuration().customHeaders == ["X-Tenant": "tenant-b"])
            #expect(settings.profiles.first { $0.id == firstID }?.model == "draft-a")
            #expect(try settings.credentials(for: address, profileID: firstID).key == (replacement ?? "key-a"))
            #expect(try settings.credentials(for: address, profileID: firstID).headers == ["X-Tenant": "draft-tenant-a"])

            // An externally deleted editing target cannot be saved into B or resurrected.
            model.stringValue = "deleted-draft"
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: model))
            try settings.deleteProfile(firstID)
            #expect(settings.activeProfileID == secondID)
            #expect(model.stringValue == "model-b")
            #expect(headers.string == "X-Tenant: tenant-b")
            save.performClick(nil)
            #expect(settings.profiles.count == 1)
            #expect(try settings.configuration().apiKey == "key-b")
        }
    }

    @Test func settingsWindowReadsDraftOriginCredentialsFromItsOwnProfile() throws {
        _ = NSApplication.shared
        let domain = "AISettingsUITests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AISettings(defaults: defaults, keychain: MemoryCredentials())
        let firstID = settings.activeProfileID
        let firstAddress = "https://first.example/v1"
        let secondAddress = "https://second.example/v1"
        try settings.save(configuration: AIConfiguration(baseURL: secondAddress, model: "a", apiKey: "a-second",
                                                         customHeaders: ["X-Tenant": "a-second"]), apiKeyUpdate: "a-second")
        try settings.save(configuration: AIConfiguration(baseURL: firstAddress, model: "a", apiKey: "a-first"), apiKeyUpdate: "a-first")
        let secondID = settings.addProfile(name: "Second")
        try settings.save(configuration: AIConfiguration(baseURL: secondAddress, model: "b", apiKey: "b-second",
                                                         customHeaders: ["X-Tenant": "b-second"]), apiKeyUpdate: "b-second")
        settings.activateProfile(firstID)
        let controller = AISettingsViewController(settings: settings)
        let controls = descendants(controller.view)
        let endpoint = try #require(controls.compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == "https://api.example.com/v1"
        })
        endpoint.stringValue = secondAddress
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: endpoint))
        settings.activateProfile(secondID)
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: endpoint))
        let headers = try #require(controls.compactMap { $0 as? NSTextView }.first)
        #expect(headers.string == "X-Tenant: a-second")
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        save.performClick(nil)
        #expect(settings.activeProfileID == secondID)
        #expect(try settings.configuration().apiKey == "b-second")
        #expect(try settings.configuration().customHeaders == ["X-Tenant": "b-second"])
        #expect(settings.profiles.first { $0.id == firstID }?.baseURL == secondAddress)
        #expect(try settings.credentials(for: secondAddress, profileID: firstID).key == "a-second")
    }

    @Test func settingsWindowCanReplaceOrRemoveCorruptCredentialsWithoutLosingHealthyHeaders() throws {
        _ = NSApplication.shared
        for corrupt in [false, true] {
            for remove in [false, true] {
                let domain = "AISettingsUITests.\(UUID())"
                let defaults = UserDefaults(suiteName: domain)!
                defer { defaults.removePersistentDomain(forName: domain) }
                let keychain = MemoryCredentials()
                let initial = AISettings(defaults: defaults, keychain: keychain)
                let address = "https://example.com/v1"
                try initial.save(configuration: AIConfiguration(baseURL: address, model: "m", apiKey: "original",
                                                                customHeaders: ["X-Tenant": "keep-header"]), apiKeyUpdate: "original")
                if corrupt {
                    let account = "ai-naming-api-key@\(initial.activeProfileID.uuidString):https://example.com"
                    keychain.items[account] = AISettings.Credentials.prefix + "{broken"
                }
                let settings = AISettings(defaults: defaults, keychain: keychain)
                let controller = AISettingsViewController(settings: settings)
                let controls = descendants(controller.view)
                if remove {
                    let removeKey = try #require(controls.compactMap { $0 as? NSButton }.first {
                        $0.title == String(localized: "Remove saved key")
                    })
                    #expect(removeKey.isEnabled)
                    removeKey.performClick(nil)
                } else {
                    let key = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
                    key.stringValue = "replacement"
                    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
                }
                let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
                save.performClick(nil)
                let credentials = try settings.credentials(for: address)
                #expect(credentials.key == (remove ? "" : "replacement"))
                #expect(credentials.headers == (corrupt ? [:] : ["X-Tenant": "keep-header"]))
            }
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap { descendants($0) }
    }

}

@MainActor
private final class MemoryCredentials: AICredentialStore {
    var items: [String: String] = [:]
    var reads: [String] = []
    var failedWrites: Set<String> = []
    var failedReads: Set<String> = []
    var failedDeletes: Set<String> = []
    func readAPIKey(account: String) throws -> String? {
        reads.append(account)
        if failedReads.contains(account) { throw AISettingsError.keychainReadFailed }
        return items[account]
    }
    func storeAPIKey(_ value: String, account: String) throws {
        if failedWrites.contains(account) { throw AISettingsError.keychainWriteFailed }
        items[account] = value.isEmpty ? nil : value
    }
    func deleteAPIKey(account: String) throws {
        if failedDeletes.contains(account) { throw AISettingsError.keychainWriteFailed }
        items[account] = nil
    }
}

@Suite(.serialized)
@MainActor
struct AISettingsCredentialCacheTests {
    @MainActor
    private struct Fixture {
        let domain = "AISettingsCredentialCacheTests.\(UUID())"
        let defaults: UserDefaults
        let keychain = MemoryCredentials()
        let settings: AISettings
        let configuration = AIConfiguration(baseURL: "https://example.com/v1", model: "m", apiKey: "",
                                            authentication: .none, customHeaders: ["X-Tenant": "tenant"])
        var account: String { "ai-naming-api-key@\(settings.activeProfileID.uuidString):https://example.com" }

        init() throws {
            defaults = UserDefaults(suiteName: domain)!
            let initial = AISettings(defaults: defaults, keychain: keychain)
            try initial.save(configuration: configuration, apiKeyUpdate: "original")
            settings = AISettings(defaults: defaults, keychain: keychain)
        }

        func cleanUp() { defaults.removePersistentDomain(forName: domain) }
    }

    @Test func initializationIsLazyAndChatSettingsAndTranslationShareOneRead() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let snapshot = AITranslationEngine.ProfileSnapshot(settings: f.settings, pinnedID: nil)
        #expect(f.keychain.reads.isEmpty)
        for _ in 0..<5 {
            #expect(try f.settings.configuration().apiKey == "original")
            let credentials = try f.settings.credentials(for: " https://EXAMPLE.com:443/another-path ")
            #expect(credentials.key == "original")
            #expect(credentials.headers == f.configuration.customHeaders)
            #expect(try snapshot.resolve(in: f.settings).apiKey == "original")
        }
        #expect(f.keychain.reads == [f.account])
        let relaunched = AISettings(defaults: f.defaults, keychain: f.keychain)
        #expect(f.keychain.reads == [f.account])
        #expect(try relaunched.configuration().apiKey == "original")
        #expect(f.keychain.reads == [f.account, f.account])
    }

    @Test func missingCredentialIsCachedAndSaveReplacesTheMissingEntry() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        f.keychain.items[f.account] = nil
        for _ in 0..<3 { #expect(try f.settings.configuration().apiKey.isEmpty) }
        #expect(f.keychain.reads == [f.account])
        try f.settings.save(configuration: f.configuration, apiKeyUpdate: "new-key")
        #expect(try f.settings.configuration().apiKey == "new-key")
        #expect(f.keychain.reads == [f.account])
    }

    @Test func saveRefreshesKeyAndHeadersAndRemovalClearsCachedSecrets() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        #expect(try f.settings.configuration().apiKey == "original")
        var edited = f.configuration
        edited.customHeaders = ["X-Tenant": "updated"]
        try f.settings.save(configuration: edited, apiKeyUpdate: " replacement ")
        #expect(try f.settings.configuration().apiKey == "replacement")
        #expect(try f.settings.configuration().customHeaders == edited.customHeaders)
        try f.settings.save(configuration: edited, apiKeyUpdate: nil)
        #expect(try f.settings.configuration().apiKey == "replacement")
        edited.customHeaders = [:]
        try f.settings.save(configuration: edited, apiKeyUpdate: "")
        #expect(try f.settings.configuration().apiKey.isEmpty)
        #expect(try f.settings.configuration().customHeaders.isEmpty)
        #expect(f.keychain.items[f.account] == nil)
        #expect(f.keychain.reads == [f.account])
    }

    @Test func cachesAreIsolatedByProfileAndOriginAndDeletionKeepsOtherProfilesUsable() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let firstID = f.settings.activeProfileID
        #expect(try f.settings.configuration().apiKey == "original")
        let secondOrigin = AIConfiguration(baseURL: "https://second.example/v1", model: "m", apiKey: "")
        try f.settings.save(configuration: secondOrigin, apiKeyUpdate: "second-origin")
        #expect(try f.settings.credentials(for: f.configuration.baseURL).key == "original")
        #expect(try f.settings.configuration().apiKey == "second-origin")
        let secondID = f.settings.addProfile(name: "Second")
        try f.settings.save(configuration: f.configuration, apiKeyUpdate: "second-profile")
        f.settings.activateProfile(firstID)
        #expect(try f.settings.configuration().apiKey == "second-origin")
        try f.settings.deleteProfile(firstID)
        #expect(f.settings.activeProfileID == secondID)
        #expect(try f.settings.configuration().apiKey == "second-profile")
        #expect(throws: AIServiceError.missingConfiguration) {
            try f.settings.credentials(for: f.configuration.baseURL, profileID: firstID)
        }
        #expect(f.keychain.items.count == 1)
        #expect(f.keychain.reads.count == 1)
    }

    @Test func readAndWriteFailuresDoNotCacheErrorsOrUncommittedValues() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        f.keychain.failedReads.insert(f.account)
        #expect(throws: AISettingsError.self) { try f.settings.configuration() }
        f.keychain.failedReads.remove(f.account)
        #expect(try f.settings.configuration().apiKey == "original")
        #expect(f.keychain.reads == [f.account, f.account])
        f.keychain.failedWrites.insert(f.account)
        #expect(throws: AISettingsError.self) {
            try f.settings.save(configuration: f.configuration, apiKeyUpdate: "not-saved")
        }
        for _ in 0..<3 { #expect(try f.settings.configuration().apiKey == "original") }
        #expect(f.keychain.reads == [f.account, f.account, f.account])
    }

    @Test func partialProfileDeletionDoesNotServeDeletedCachedCredentials() throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let id = f.settings.activeProfileID
        let firstAccount = f.account
        #expect(try f.settings.configuration().apiKey == "original")
        let secondOrigin = AIConfiguration(baseURL: "https://second.example/v1", model: "m", apiKey: "")
        try f.settings.save(configuration: secondOrigin, apiKeyUpdate: "second-origin")
        let secondAccount = "ai-naming-api-key@\(id.uuidString):https://second.example"
        _ = f.settings.addProfile(name: "Keep")
        f.keychain.failedDeletes.insert(secondAccount)
        #expect(throws: AISettingsError.self) { try f.settings.deleteProfile(id) }
        #expect(f.keychain.items[firstAccount] == nil)
        #expect(try f.settings.credentials(for: f.configuration.baseURL, profileID: id).key.isEmpty)
        #expect(try f.settings.configuration(profileID: id).apiKey == "second-origin")
        #expect(f.keychain.reads == [firstAccount, secondAccount])
        f.keychain.failedDeletes.remove(secondAccount)
        try f.settings.deleteProfile(id)
        #expect(f.keychain.items.isEmpty)
    }

    @Test(arguments: [false, true])
    func corruptCredentialCanBeReplacedOrRemovedWithoutAnotherRead(remove: Bool) throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        f.keychain.items[f.account] = AISettings.Credentials.prefix + "{broken"
        for _ in 0..<2 { #expect(throws: DecodingError.self) { try f.settings.configuration() } }
        #expect(f.keychain.reads == [f.account])
        var edited = f.configuration
        edited.customHeaders = [:]
        try f.settings.save(configuration: edited, apiKeyUpdate: remove ? "" : "repaired")
        #expect(try f.settings.configuration().apiKey == (remove ? "" : "repaired"))
        #expect(try f.settings.configuration().customHeaders.isEmpty)
        #expect(f.keychain.reads == [f.account])
    }

    @Test(arguments: [false, true])
    func legacyReadsIncludingMissingKeysAreCachedAndMigrationRefreshesBothOrigins(hasKey: Bool) throws {
        let domain = "AISettingsCredentialCacheTests.\(UUID())"
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("https://legacy.example/v1", forKey: "aiNaming.baseURL")
        defaults.set("m", forKey: "aiNaming.model")
        defaults.set("none", forKey: "aiNaming.authentication")
        defaults.set("X-Tenant: legacy-header", forKey: "aiNaming.customHeaders")
        let keychain = MemoryCredentials()
        keychain.items["ai-naming-api-key"] = hasKey ? "legacy-key" : nil
        let settings = AISettings(defaults: defaults, keychain: keychain)
        #expect(keychain.reads.isEmpty)
        for _ in 0..<3 {
            #expect(try settings.configuration().apiKey == (hasKey ? "legacy-key" : ""))
        }
        let edited = AIConfiguration(baseURL: "https://new.example/v1", model: "m", apiKey: "")
        try settings.save(configuration: edited, apiKeyUpdate: "new-key")
        #expect(try settings.configuration().apiKey == "new-key")
        let old = try settings.credentials(for: "https://legacy.example/other")
        #expect(old.key == (hasKey ? "legacy-key" : ""))
        #expect(old.headers == ["X-Tenant": "legacy-header"])
        #expect(keychain.items["ai-naming-api-key"] == nil)
        #expect(keychain.reads == ["ai-naming-api-key"])
    }
}

@MainActor
struct ChatTranscriptMarkdownTests {
    @Test func assistantMarkdownHasNativeStylesWhileTheQuestionStaysLiteral() throws {
        let answer = """
            ## 做法

            3. **先运行** `swift test`
               - 然后检查输出

            ```swift
            let example = "**原样保留**"
              print(example)
            ```

            更多信息见[文档](https://example.com/docs)。
            """
        let question = "# 用户原文 **不要改动**"
        var renderer = ChatTranscriptRenderer()
        let storage = NSTextStorage()
        let state = ChatTranscriptRenderer.State(messages: [.init(role: "user", content: question),
                                                             .init(role: "assistant", content: answer)])
        let changed = renderer.render(state, into: storage)
        #expect(changed)
        let text = storage.string as NSString
        #expect(text.contains(question))
        #expect(!text.contains("## 做法"))
        #expect(text.contains("3.\t先运行 swift test"))
        #expect(text.contains("•\t然后检查输出"))
        #expect(!text.contains("```"))
        #expect(text.contains("let example = \"**原样保留**\"\n  print(example)"))
        func attribute<T>(_ key: NSAttributedString.Key, at substring: String, as type: T.Type) throws -> T {
            let location = text.range(of: substring).location
            try #require(location != NSNotFound)
            return try #require(storage.attribute(key, at: location, effectiveRange: nil) as? T)
        }
        let heading = try attribute(.font, at: "做法", as: NSFont.self)
        let body = try attribute(.font, at: "更多信息", as: NSFont.self)
        #expect(heading.pointSize > body.pointSize)
        let emphasis = try attribute(.font, at: "先运行", as: NSFont.self)
        #expect(emphasis != body)
        #expect(try attribute(.font, at: "swift test", as: NSFont.self).isFixedPitch)
        #expect(try attribute(.font, at: "print(example)", as: NSFont.self).isFixedPitch)
        #expect(try attribute(.link, at: "文档", as: URL.self).absoluteString == "https://example.com/docs")
        let item = try attribute(.paragraphStyle, at: "先运行", as: NSParagraphStyle.self)
        let nested = try attribute(.paragraphStyle, at: "然后检查输出", as: NSParagraphStyle.self)
        #expect(item.headIndent > item.firstLineHeadIndent)
        #expect(nested.firstLineHeadIndent > item.firstLineHeadIndent)
        #expect(state.messages.last?.content == answer)
    }

    @Test func streamingAndCompletedAnswersProduceTheSameLayout() {
        var renderer = ChatTranscriptRenderer()
        let storage = NSTextStorage()
        let earlier: [ChatMessage] = [.init(role: "user", content: "first"), .init(role: "assistant", content: "**previous**")]
        var state = ChatTranscriptRenderer.State(messages: earlier, pendingQuestion: "follow-up")
        let chunks = ["# 标", "题\n\n**重", "点**\n\n``", "`swift\nlet x = ", "42\n```"]
        for chunk in chunks {
            state.partialAnswer += chunk
            let changed = renderer.render(state, into: storage)
            #expect(changed)
            #expect(storage.string.contains("previous"))
        }
        let streamed = NSAttributedString(attributedString: storage)
        state.messages += [.init(role: "user", content: "follow-up"), .init(role: "assistant", content: state.partialAnswer)]
        state.pendingQuestion = nil
        state.partialAnswer = ""
        let changed = renderer.render(state, into: storage)
        #expect(changed)
        #expect(streamed.isEqual(to: storage))
        let repeated = renderer.render(state, into: storage)
        #expect(!repeated)
    }
}
