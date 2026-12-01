import Combine
import Foundation

@MainActor
final class AppState: ObservableObject {
    @Published var inputText: String = ""
    @Published var outputText: String = ""
    @Published var isTranslating: Bool = false
    @Published var error: TranslationError?
    @Published var sourceLanguage: SupportedLanguage = .auto
    @Published var targetLanguage: SupportedLanguage = .english
    @Published var activeTab: Tab = .chat
    @Published var currentEngineType: TranslationEngineType = .apple
    @Published var isPanelPinned: Bool = false

    /// Set to `true` while programmatically replaying content into input/output —
    /// e.g. clicking a history row, or swapping the translation direction. The
    /// `$inputText` subscriber checks this flag and skips kicking off a
    /// debounced translation, so these manual writes show the intended content
    /// instead of silently re-issuing a fresh request.
    var isReplayingContent: Bool = false

    /// Panel tabs in display order. Chat comes first: it is the home tab the
    /// panel opens on and returns to after the idle-retention reset.
    enum Tab: Sendable, CaseIterable {
        case chat
        case translate
        case history
        case settings
    }

    func clearContent() {
        inputText = ""
        outputText = ""
        error = nil
        isTranslating = false
    }
}
