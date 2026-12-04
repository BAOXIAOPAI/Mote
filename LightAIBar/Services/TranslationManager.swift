import Foundation
import SwiftData

extension Notification.Name {
    static let translationHistoryDidChange = Notification.Name("LightAIBar.translationHistoryDidChange")
}

@MainActor
final class TranslationManager {
    let appleEngine = AppleTranslationEngine()
    private var debounceTask: Task<Void, Never>?
    private let historyLimit = 500

    /// Non-nil while a session is open — translations mutate it instead of inserting new rows.
    private var currentSessionRecord: TranslationRecord?

    private var settings: AppSettings { SharedEnvironment.shared.appSettings }

    private struct ChainSettings {
        let engines: [TranslationEngineType]
        let timeoutSeconds: Int
        let ai: (profile: AITranslationEngine.ProfileSnapshot, prompt: AITranslationPrompt)?

        @MainActor
        init(_ settings: AppSettings) {
            engines = settings.activeEngines
            timeoutSeconds = settings.engineTimeoutSeconds
            ai = engines.contains(.ai)
                ? (.init(settings: .shared, pinnedID: settings.aiTranslationProfileID), settings.aiTranslationPrompt)
                : nil
        }
    }

    func translateWithDebounce(appState: AppState) {
        debounceTask?.cancel()

        let input = appState.inputText
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            appState.outputText = ""
            appState.error = nil
            appState.isTranslating = false
            currentSessionRecord = nil
            // Every time the input returns to empty, snap the displayed
            // "current engine" tag back to the list head. The next translation
            // will start its chain walk from the same top-priority position,
            // so the indicator matches what's actually about to run.
            if let first = settings.activeEngines.first {
                appState.currentEngineType = first
            }
            return
        }

        // Same source and target → there's nothing to translate. Echo the
        // input straight through (no debounce, no spinner, no engine call).
        if appState.sourceLanguage != .auto && appState.sourceLanguage == appState.targetLanguage {
            appState.outputText = appState.inputText
            appState.error = nil
            appState.isTranslating = false
            return
        }

        let chain = ChainSettings(settings)
        appState.isTranslating = true
        appState.error = nil

        debounceTask = Task {
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }

            // Resolve Auto here so Apple Translation doesn't pop its own language picker.
            let detectedSource = appState.sourceLanguage == .auto
                ? SupportedLanguage.detect(in: text)
                : appState.sourceLanguage
            let target = resolveTargetLanguage(
                target: appState.targetLanguage,
                text: text
            )

            await runChain(chain, input: input, trimmedText: text, source: detectedSource, target: target, appState: appState)
        }
    }

    private func runChain(
        _ chain: ChainSettings,
        input: String,
        trimmedText: String,
        source: SupportedLanguage,
        target: SupportedLanguage,
        appState: AppState
    ) async {
        do {
            let result = try await Self.firstSuccessfulTranslation(
                through: chain.engines, from: source, to: target
            ) { type in
                appState.currentEngineType = type
                let timeout = Duration.seconds(chain.timeoutSeconds)
                switch type {
                case .apple:
                    return (AppleTranslationEngineAdapter(), trimmedText, timeout)
                case .google:
                    return (GoogleTranslationEngine(timeout: TimeInterval(chain.timeoutSeconds)), trimmedText, timeout)
                case .ai:
                    guard let ai = chain.ai else { throw AIServiceError.missingConfiguration }
                    let engine = try AITranslationEngine(settings: .shared, profile: ai.profile, prompt: ai.prompt)
                    return (engine, input, engine.timeout)
                }
            }
            guard !Task.isCancelled else { return }
            appState.outputText = result.translatedText
            appState.currentEngineType = result.engineType
            appState.error = nil
            saveHistoryRecord(
                sourceText: result.engineType == .ai ? input : trimmedText,
                targetText: result.translatedText,
                sourceLanguage: result.detectedSourceLanguage ?? source,
                targetLanguage: target,
                engineType: result.engineType
            )
        } catch {
            guard !Task.isCancelled else { return }
            appState.outputText = ""
            appState.error = (error as? TranslationError) ?? .allEnginesFailed
        }
        appState.isTranslating = false
    }

    /// Construct engines lazily: an earlier success never touches AI credentials
    /// or sends the input to a later provider. Each attempt has its own deadline.
    static func firstSuccessfulTranslation(
        through list: [TranslationEngineType],
        from source: SupportedLanguage,
        to target: SupportedLanguage,
        attempt: (TranslationEngineType) throws -> (engine: any TranslationEngineProtocol, text: String, timeout: Duration)
    ) async throws -> TranslationResult {
        var missingPacks: [SupportedLanguage]?
        var aiError: TranslationError?

        for type in list {
            try Task.checkCancellation()
            do {
                let (engine, text, timeout) = try attempt(type)
                let result = try await withEngineTimeout(timeout) {
                    try await engine.translate(text: text, from: source, to: target)
                }
                try Task.checkCancellation()
                return result
            } catch {
                try Task.checkCancellation()
                if case .languagePackNotInstalled(let missing) = error as? TranslationError {
                    missingPacks = missing
                } else if type == .ai {
                    // Do not put arbitrary server diagnostics (which may echo the
                    // source text) into the compact translation panel.
                    let message: String
                    if case .httpFailure(let status, _) = error as? AIServiceError {
                        message = AIServiceError.httpFailure(statusCode: status, detail: nil).localizedMessage
                    } else if error as? EngineError == .timedOut {
                        message = AIServiceError.timedOut.localizedMessage
                    } else if case .providerFailure = error as? AIServiceError {
                        message = AIServiceError.serverError.localizedMessage
                    } else {
                        message = (error as? LocalizedError)?.errorDescription ?? AIServiceError.networkError.localizedMessage
                    }
                    aiError = .engineError(message)
                }
            }
        }

        if let missingPacks { throw TranslationError.languagePackNotInstalled(missingPacks) }
        throw aiError ?? TranslationError.allEnginesFailed
    }

    func cancelTranslation() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    /// End the current history session. The next saved translation will start
    /// a fresh row instead of mutating the previous one. Call this when the
    /// session boundary is forced by something other than the input going
    /// empty — e.g. restoring a history row, or deleting rows out from under
    /// the in-flight session.
    func endCurrentSession() {
        currentSessionRecord = nil
    }

    // MARK: - History

    private func saveHistoryRecord(
        sourceText: String,
        targetText: String,
        sourceLanguage: SupportedLanguage,
        targetLanguage: SupportedLanguage,
        engineType: TranslationEngineType
    ) {
        let context = SharedEnvironment.shared.modelContainer.mainContext

        if let existing = currentSessionRecord, !existing.isDeleted {
            existing.sourceText = sourceText
            existing.targetText = targetText
            existing.sourceLanguage = sourceLanguage.rawValue
            existing.targetLanguage = targetLanguage.rawValue
            existing.engineType = engineType.rawValue
            existing.timestamp = Date()
        } else {
            let record = TranslationRecord(
                sourceText: sourceText,
                targetText: targetText,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                engineType: engineType
            )
            context.insert(record)
            currentSessionRecord = record
        }

        let descriptor = FetchDescriptor<TranslationRecord>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        if let allRecords = try? context.fetch(descriptor) {
            // Only unfavorited records count toward the cap: a favorite means
            // "keep this around", so letting the trim evict old favorites
            // would silently break the promise the user made when they
            // starred the row.
            let trimmable = allRecords.filter { $0.favoritedAt == nil }
            if trimmable.count > historyLimit {
                for record in trimmable.suffix(from: historyLimit) {
                    context.delete(record)
                }
            }
        }

        NotificationCenter.default.post(name: .translationHistoryDidChange, object: nil)
    }

    // MARK: - Language Resolution

    private func resolveTargetLanguage(
        target: SupportedLanguage,
        text: String
    ) -> SupportedLanguage {
        guard target == .auto else { return target }

        let detectedLanguage = SupportedLanguage.detect(in: text)
        if detectedLanguage.isChinese {
            return .english
        } else {
            return .simplifiedChinese
        }
    }
}

/// Cancel the in-flight URLSession request or Apple adapter's continuation on
/// timeout. The group waits for that cancellation before advancing the chain.
private func withEngineTimeout<T: Sendable>(
    _ timeout: Duration,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask {
            try await operation()
        }
        group.addTask {
            try await Task.sleep(for: timeout)
            throw EngineError.timedOut
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else {
            throw EngineError.timedOut
        }
        return first
    }
}
