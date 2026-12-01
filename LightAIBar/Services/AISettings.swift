import Foundation
import Security

struct AIConfiguration: Sendable {
    let baseURL: String
    let model: String
    let apiKey: String

    /// Accept an API base URL or a complete Chat Completions URL.
    func endpointURL(requireAPIKey: Bool = true) throws -> URL {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIServiceError.missingConfiguration
        }
        guard var components = URLComponents(string: address),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else {
            throw AIServiceError.invalidEndpoint
        }

        let isLoopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        let scheme = components.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && isLoopback) else {
            throw AIServiceError.invalidEndpoint
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requireAPIKey || isLoopback || !key.isEmpty else { throw AIServiceError.missingConfiguration }
        guard !key.contains("\r"), !key.contains("\n") else {
            throw AIServiceError.missingConfiguration
        }

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        components.path = path
        guard let url = components.url else { throw AIServiceError.invalidEndpoint }
        return url
    }
}

enum AIServiceError: Error, LocalizedError, Sendable, Equatable {
    case missingConfiguration
    case invalidEndpoint
    case unauthorized
    case rateLimited
    case timedOut
    case serverError
    case networkError

    var localizedMessage: String {
        switch self {
        case .missingConfiguration:
            String(localized: "Configure the AI service URL, model, and API key in Settings first.")
        case .invalidEndpoint:
            String(localized: "Use an HTTPS API URL. HTTP is only supported for localhost.")
        case .unauthorized:
            String(localized: "The AI service rejected the API key. Check your AI settings.")
        case .rateLimited:
            String(localized: "The AI service rate limit or quota was reached. Try again later.")
        case .timedOut:
            String(localized: "The AI request timed out. Please try again.")
        case .serverError:
            String(localized: "The AI service could not complete the request. Check the URL and model, then retry.")
        case .networkError:
            String(localized: "Could not connect to the AI service. Check your connection and settings.")
        }
    }

    var errorDescription: String? { localizedMessage }
}

/// Provider preferences and credentials are separate from ordinary translation
/// engines. Constructing this object never asks the Keychain for a credential.
@MainActor
final class AISettings {
    static let shared = AISettings()
    static let didChangeNotification = Notification.Name("AISettingsDidChange")

    private let defaults: UserDefaults
    private let keychainService: String
    private let keychainAccount = "ai-naming-api-key"

    var baseURL: String { defaults.string(forKey: Keys.baseURL) ?? "" }
    var model: String { defaults.string(forKey: Keys.model) ?? "" }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        keychainService = (Bundle.main.bundleIdentifier ?? "com.baoxiaopai.LightAIBar") + ".ai-naming"
    }

    func configuration() throws -> AIConfiguration {
        let configuration = AIConfiguration(
            baseURL: baseURL,
            model: model,
            apiKey: try loadAPIKey()
        )
        _ = try configuration.endpointURL()
        return configuration
    }

    /// Called only when the user opens AI settings or explicitly uses AI.
    func loadAPIKey() throws -> String {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw AISettingsError.keychainReadFailed
        }
        return value
    }

    /// `nil` preserves the stored key; an empty string explicitly deletes it.
    /// Write the secret first so a failed Keychain operation never reports a
    /// successfully saved provider configuration.
    func save(baseURL: String, model: String, apiKeyUpdate: String?) throws {
        let cleanBaseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if let apiKeyUpdate {
            try storeAPIKey(apiKeyUpdate.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        defaults.set(cleanBaseURL, forKey: Keys.baseURL)
        defaults.set(cleanModel, forKey: Keys.model)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private var keychainQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
    }

    private func storeAPIKey(_ value: String) throws {
        if value.isEmpty {
            let status = SecItemDelete(keychainQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw AISettingsError.keychainWriteFailed
            }
            return
        }
        let data = Data(value.utf8)
        let attributes = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(keychainQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var item = keychainQuery
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw AISettingsError.keychainWriteFailed
            }
        } else if updateStatus != errSecSuccess {
            throw AISettingsError.keychainWriteFailed
        }
    }

    private enum Keys {
        static let baseURL = "aiNaming.baseURL"
        static let model = "aiNaming.model"
    }
}

enum AISettingsError: LocalizedError {
    case keychainReadFailed
    case keychainWriteFailed

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed:
            String(localized: "Could not read the API key from Keychain. Unlock your Keychain and reopen AI settings.")
        case .keychainWriteFailed:
            String(localized: "Could not save the API key to Keychain. Your settings have not been saved.")
        }
    }
}
