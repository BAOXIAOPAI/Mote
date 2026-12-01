import Foundation

/// Google translation via an undocumented endpoint identified by its
/// `dict-chrome-ex` client value. It requires no API key or signed token.
struct GoogleTranslationEngine: TranslationEngineProtocol {
    let engineType: TranslationEngineType = .google
    let timeout: TimeInterval
    private let session: URLSession

    init(timeout: TimeInterval = 5, session: URLSession = .shared) {
        self.timeout = timeout
        self.session = session
    }

    func translate(
        text: String,
        from source: SupportedLanguage,
        to target: SupportedLanguage
    ) async throws -> TranslationResult {
        guard var components = URLComponents(
            string: "https://clients5.google.com/translate_a/t"
        ) else {
            throw EngineError.invalidRequest
        }
        components.queryItems = [
            URLQueryItem(name: "client", value: "dict-chrome-ex"),
            URLQueryItem(name: "sl", value: source == .auto ? "auto" : (source.googleCode ?? "auto")),
            URLQueryItem(name: "tl", value: target.googleCode ?? "en"),
            URLQueryItem(name: "q", value: text),
        ]

        guard let url = components.url else {
            throw EngineError.invalidRequest
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw EngineError.networkError
        }
        guard httpResponse.statusCode == 200 else {
            throw EngineError.apiError(httpResponse.statusCode)
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let first = root.first else {
            throw EngineError.parseError
        }

        let translatedText: String
        let detectedLanguageCode: String?
        if let text = first as? String {
            translatedText = text
            detectedLanguageCode = nil
        } else if let values = first as? [Any],
                  let text = values.first as? String {
            translatedText = text
            detectedLanguageCode = values.dropFirst().compactMap { $0 as? String }.first
        } else {
            throw EngineError.parseError
        }

        guard !translatedText.isEmpty else {
            throw EngineError.parseError
        }

        let detectedSource = detectedLanguageCode
            .map { SupportedLanguage.from(languageCode: $0) }

        return TranslationResult(
            translatedText: translatedText,
            detectedSourceLanguage: detectedSource,
            engineType: .google
        )
    }
}

// MARK: - Language Codes

extension SupportedLanguage {
    var googleCode: String? {
        switch self {
        case .auto: nil
        case .english: "en"
        case .simplifiedChinese: "zh-CN"
        case .traditionalChinese: "zh-TW"
        case .japanese: "ja"
        case .korean: "ko"
        case .french: "fr"
        case .german: "de"
        case .spanish: "es"
        case .portuguese: "pt"
        case .italian: "it"
        case .russian: "ru"
        case .arabic: "ar"
        case .hindi: "hi"
        case .thai: "th"
        case .vietnamese: "vi"
        case .indonesian: "id"
        case .turkish: "tr"
        case .polish: "pl"
        case .dutch: "nl"
        case .ukrainian: "uk"
        }
    }
}

/// Internal failure flavors thrown by Google's web endpoint and the engine
/// timeout race. The translation manager only switches on TranslationError;
/// these are caught and `continue`d, so they don't carry localized messages.
enum EngineError: Error, Sendable, Equatable {
    case networkError
    case apiError(Int)
    case parseError
    case timedOut
    case invalidRequest
}
