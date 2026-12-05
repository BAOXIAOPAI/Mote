import Foundation
import Security
import LocalAuthentication

enum AIAuthentication: String, CaseIterable, Codable, Sendable {
    case bearer
    case apiKey
    case none
}

enum AITokenLimitField: String, CaseIterable, Codable, Sendable {
    case maxTokens = "max_tokens"
    case maxCompletionTokens = "max_completion_tokens"
}

enum AISystemRole: String, CaseIterable, Codable, Sendable {
    case system
    case developer
    case none
}

enum AIReasoningDisplayMode: String, CaseIterable, Codable, Sendable {
    case hidden
    case collapsed
    case shown
}

struct AIConfiguration: Equatable, Sendable {
    let baseURL: String
    let model: String
    var apiKey: String
    var useExactURL = false
    var profileID: UUID?
    var authentication: AIAuthentication
    var customHeaders: [String: String]
    var allowsInsecureHTTP: Bool
    var streaming: Bool
    var maxOutputTokens: Int?
    var tokenLimitField: AITokenLimitField
    var systemRole: AISystemRole
    var timeoutInterval: TimeInterval
    var reasoningDisplayMode: AIReasoningDisplayMode
    var supportsImages: Bool
    var supportsFiles: Bool
    var supportsTools: Bool

    init(
        baseURL: String,
        model: String,
        apiKey: String,
        authentication: AIAuthentication = .bearer,
        customHeaders: [String: String] = [:],
        allowsInsecureHTTP: Bool = false,
        streaming: Bool = true,
        maxOutputTokens: Int? = nil,
        tokenLimitField: AITokenLimitField = .maxCompletionTokens,
        systemRole: AISystemRole = .system,
        useExactURL: Bool = false,
        timeoutInterval: TimeInterval = 120,
        reasoningDisplayMode: AIReasoningDisplayMode = .collapsed,
        supportsImages: Bool = true,
        supportsFiles: Bool = true,
        supportsTools: Bool = false
    ) {
        self.useExactURL = useExactURL
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
        self.authentication = authentication
        self.customHeaders = customHeaders
        self.allowsInsecureHTTP = allowsInsecureHTTP
        self.streaming = streaming
        self.maxOutputTokens = maxOutputTokens
        self.tokenLimitField = tokenLimitField
        self.systemRole = systemRole
        self.timeoutInterval = timeoutInterval
        self.reasoningDisplayMode = reasoningDisplayMode
        self.supportsImages = supportsImages
        self.supportsFiles = supportsFiles
        self.supportsTools = supportsTools
    }

    func validateAttachment(_ type: ChatAttachmentType) throws {
        if type == .image && !supportsImages { throw AIServiceError.imagesUnsupported }
        if type != .image && !supportsFiles { throw AIServiceError.filesUnsupported }
    }

    /// Accept an API base URL or a complete Chat Completions URL.
    func endpointURL(requireAPIKey: Bool = true, requireModel: Bool = true) throws -> URL {
        let address = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !requireModel || !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIServiceError.missingConfiguration
        }
        guard var components = URLComponents(string: address),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil,
              components.fragment == nil else {
            throw AIServiceError.invalidEndpoint
        }
        let sensitiveQueryNames = Set(["key", "api_key", "apikey", "api-key", "token", "access_token",
                                       "authorization", "auth", "secret", "password", "passwd", "credential", "signature"])
        guard !(components.queryItems ?? []).contains(where: { sensitiveQueryNames.contains($0.name.lowercased()) }) else {
            throw AIServiceError.invalidEndpoint
        }

        let isLoopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        let scheme = components.scheme?.lowercased()
        guard scheme == "https" || (scheme == "http" && (isLoopback || allowsInsecureHTTP)) else {
            throw AIServiceError.invalidEndpoint
        }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let needsKey = authentication != .none && requireAPIKey
        guard !needsKey || isLoopback || !key.isEmpty else { throw AIServiceError.missingConfiguration }
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AIServiceError.missingConfiguration
        }

        if useExactURL, let url = components.url { return url }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if path.isEmpty { path = "/v1" }
        if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
        components.percentEncodedPath = path
        guard let url = components.url else { throw AIServiceError.invalidEndpoint }
        return url
    }

    func validatedHeaders() throws -> [(String, String)] {
        var reserved = Set(["content-type", "accept", "host", "content-length", "connection", "transfer-encoding"])
        if authentication == .bearer { reserved.insert("authorization") }
        if authentication == .apiKey { reserved.insert("api-key") }
        var seen = Set<String>()
        var result: [(String, String)] = []
        for (name, value) in customHeaders {
            let lowercased = name.lowercased()
            let isToken = name.range(of: "^[!#$%&'*+.^_`|~0-9A-Za-z-]+$", options: .regularExpression) == name.startIndex..<name.endIndex
            guard isToken, !reserved.contains(lowercased), value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || $0 == "\t" }),
                  seen.insert(lowercased).inserted else {
                throw AIServiceError.invalidHeader
            }
            result.append((name, value))
        }
        return result
    }

    var redactedValues: [String] {
        var values = [apiKey.trimmingCharacters(in: .whitespacesAndNewlines)] + Array(customHeaders.values)
        if let authorization = customHeaders.first(where: { $0.key.lowercased() == "authorization" })?.value,
           let separator = authorization.firstIndex(of: " ") {
            values.append(String(authorization[separator...]).trimmingCharacters(in: .whitespaces))
        }
        return values
    }

    static func parseHeaders(_ text: String) throws -> [String: String] {
        var headers: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: ":") else { throw AIServiceError.invalidHeader }
            let name = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard headers[name] == nil else { throw AIServiceError.invalidHeader }
            headers[name] = value
        }
        let probe = AIConfiguration(baseURL: "https://example.com", model: "model", apiKey: "", authentication: .none, customHeaders: headers)
        _ = try probe.validatedHeaders()
        return headers
    }
}

struct AIProviderProfile: Codable, Identifiable, Sendable {
    var useExactURL: Bool?
    var id: UUID
    var name: String
    var baseURL: String
    var model: String
    var authentication: AIAuthentication
    var customHeaders: [String: String]
    var allowsInsecureHTTP: Bool
    var streaming: Bool
    var maxOutputTokens: Int?
    var tokenLimitField: AITokenLimitField
    var systemRole: AISystemRole
    var timeoutInterval: TimeInterval
    var reasoningDisplayMode: AIReasoningDisplayMode
    var supportsImages: Bool
    var supportsFiles: Bool
    var supportsTools: Bool

    private enum CodingKeys: String, CodingKey {
        case useExactURL, id, name, baseURL, model, authentication, customHeaders
        case allowsInsecureHTTP, streaming, maxOutputTokens, tokenLimitField, systemRole, timeoutInterval
        case reasoningDisplayMode, supportsImages, supportsFiles, supportsTools
    }

    init(id: UUID = UUID(), name: String, configuration: AIConfiguration) {
        self.id = id
        self.name = name
        baseURL = configuration.baseURL
        model = configuration.model
        authentication = configuration.authentication
        useExactURL = configuration.useExactURL
        customHeaders = [:]
        allowsInsecureHTTP = configuration.allowsInsecureHTTP
        streaming = configuration.streaming
        maxOutputTokens = configuration.maxOutputTokens
        tokenLimitField = configuration.tokenLimitField
        systemRole = configuration.systemRole
        timeoutInterval = configuration.timeoutInterval
        reasoningDisplayMode = configuration.reasoningDisplayMode
        supportsImages = configuration.supportsImages
        supportsFiles = configuration.supportsFiles
        supportsTools = configuration.supportsTools
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        useExactURL = try values.decodeIfPresent(Bool.self, forKey: .useExactURL)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        baseURL = try values.decode(String.self, forKey: .baseURL)
        model = try values.decode(String.self, forKey: .model)
        authentication = try values.decode(AIAuthentication.self, forKey: .authentication)
        customHeaders = try values.decodeIfPresent([String: String].self, forKey: .customHeaders) ?? [:]
        allowsInsecureHTTP = try values.decode(Bool.self, forKey: .allowsInsecureHTTP)
        streaming = try values.decode(Bool.self, forKey: .streaming)
        maxOutputTokens = try values.decodeIfPresent(Int.self, forKey: .maxOutputTokens)
        tokenLimitField = try values.decodeIfPresent(AITokenLimitField.self, forKey: .tokenLimitField) ?? .maxCompletionTokens
        systemRole = try values.decodeIfPresent(AISystemRole.self, forKey: .systemRole) ?? .system
        timeoutInterval = try values.decodeIfPresent(TimeInterval.self, forKey: .timeoutInterval) ?? 120
        reasoningDisplayMode = try values.decodeIfPresent(AIReasoningDisplayMode.self, forKey: .reasoningDisplayMode) ?? .collapsed
        supportsImages = try values.decodeIfPresent(Bool.self, forKey: .supportsImages) ?? true
        supportsFiles = try values.decodeIfPresent(Bool.self, forKey: .supportsFiles) ?? true
        supportsTools = try values.decodeIfPresent(Bool.self, forKey: .supportsTools) ?? false
    }

    var configurationWithoutKey: AIConfiguration {
        AIConfiguration(baseURL: baseURL, model: model, apiKey: "", authentication: authentication,
                        customHeaders: customHeaders, allowsInsecureHTTP: allowsInsecureHTTP,
                        streaming: streaming, maxOutputTokens: maxOutputTokens,
                        tokenLimitField: tokenLimitField, systemRole: systemRole,
                        useExactURL: useExactURL ?? false, timeoutInterval: timeoutInterval,
                        reasoningDisplayMode: reasoningDisplayMode, supportsImages: supportsImages,
                        supportsFiles: supportsFiles, supportsTools: supportsTools)
    }
}

enum AIServiceError: Error, LocalizedError, Sendable, Equatable {
    case missingConfiguration
    case imagesUnsupported
    case filesUnsupported
    case invalidEndpoint
    case invalidHeader
    case invalidTimeout
    case invalidTokenLimit
    case transportSecurity
    case unauthorized
    case rateLimited
    case timedOut
    case serverError
    case httpFailure(statusCode: Int, detail: String?)
    case providerFailure(detail: String?)
    case networkError

    var localizedMessage: String {
        switch self {
        case .imagesUnsupported:
            return String(localized: "This profile does not support image input. Choose another profile or enable images in AI settings.")
        case .filesUnsupported:
            return String(localized: "This profile does not support file attachments. Choose another profile or enable files in AI settings.")
        case .missingConfiguration:
            return String(localized: "Configure a valid AI service URL, model, and required credentials in Settings first.")
        case .invalidEndpoint:
            return String(localized: "Enter a valid HTTPS API URL. Enable local HTTP explicitly for an HTTP service.")
        case .invalidTimeout:
            return String(localized: "Enter a timeout from 1 to 600 seconds.")
        case .invalidTokenLimit:
            return String(localized: "Enter a positive whole number for the output limit.")
        case .transportSecurity:
            return String(localized: "macOS blocked plain HTTP for this host. Use HTTPS or enter its local network address.")
        case .invalidHeader:
            return String(localized: "One or more custom HTTP headers are invalid or conflict with a built-in header.")
        case .unauthorized:
            return String(localized: "The AI service rejected the API key. Check your AI settings.")
        case .rateLimited:
            return String(localized: "The AI service rate limit or quota was reached. Try again later.")
        case .timedOut:
            return String(localized: "The AI request timed out. Please try again.")
        case .serverError:
            return String(localized: "The AI service could not complete the request. Check the URL and model, then retry.")
        case .httpFailure(let statusCode, let detail):
            let status: String
            switch statusCode {
            case 401, 403: status = String(localized: "Authentication failed.")
            case 429: status = String(localized: "The service rate limit was reached.")
            case 300..<400: status = String(localized: "Enter the final API URL for this redirect.")
            default: status = ""
            }
            return ["HTTP \(statusCode)", status, detail ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        case .providerFailure(let detail):
            return detail ?? String(localized: "The AI service returned an error during streaming.")
        case .networkError:
            return String(localized: "Could not connect to the AI service. Check your connection and settings.")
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
    private let keychain: any AICredentialStore
    // 仅驻留 MainActor 内存；区分未读取与已读取但不存在，init 不访问钥匙串。
    private enum CachedCredential {
        case loaded(String?)
    }
    private var credentialCache: [String: CachedCredential] = [:]
    private let legacyKeychainAccount = "ai-naming-api-key"
    private var legacyKeychainProfileID: UUID?

    private(set) var profiles: [AIProviderProfile] = []
    private(set) var activeProfileID = UUID()
    private var activeProfile: AIProviderProfile { profiles.first(where: { $0.id == activeProfileID }) ?? profiles[0] }

    var baseURL: String { activeProfile.baseURL }
    var model: String { activeProfile.model }
    init(defaults: UserDefaults = .standard, keychain: (any AICredentialStore)? = nil) {
        self.defaults = defaults
        self.keychain = keychain ?? AICredentialStoreFactory.makeDefault()
        legacyKeychainProfileID = UUID(uuidString: defaults.string(forKey: Keys.legacyKeychainProfile) ?? "")
        loadProfiles()
    }

    func configuration(profileID: UUID? = nil) throws -> AIConfiguration {
        let id = profileID ?? activeProfileID
        guard let profile = profiles.first(where: { $0.id == id }) else {
            throw AIServiceError.missingConfiguration
        }
        var configuration = profile.configurationWithoutKey
        // Validate the address before looking up credentials (including blank profiles).
        _ = try configuration.endpointURL(requireAPIKey: false)
        let credentials = try credentials(for: profile.baseURL, profileID: id)
        configuration.profileID = id
        configuration.apiKey = credentials.key
        configuration.customHeaders = credentials.headers
        _ = try configuration.endpointURL()
        _ = try configuration.validatedHeaders()
        return configuration
    }

    var usesDevelopmentCredentialFile: Bool { keychain is AIDevelopmentCredentialStore }

    /// 用户主动点击才允许旧 Keychain 授权；发送/打开设置均不调用此路径。
    func importDevelopmentCredentials(profileID: UUID) throws {
        guard let store = keychain as? AIDevelopmentCredentialStore,
              profiles.contains(where: { $0.id == profileID }) else { return }
        var accounts = keychainAccounts(profileID: profileID)
        if profileID == legacyKeychainProfileID { accounts.append(legacyKeychainAccount) }
        defer { for account in accounts { credentialCache.removeValue(forKey: account) } }
        for account in accounts { try store.importLegacyCredential(account: account) }
    }

    struct Credentials: Codable {
        static let prefix = "credentials-v1\n"
        var key = ""
        var headers: [String: String] = [:]
    }

    func credentials(for address: String) throws -> Credentials {
        try credentials(for: address, profileID: activeProfileID)
    }

    func credentials(for address: String, profileID: UUID) throws -> Credentials {
        guard let profile = profiles.first(where: { $0.id == profileID }) else {
            throw AIServiceError.missingConfiguration
        }
        let account = try keychainAccount(for: address, profileID: profileID)
        if keychainAccounts(profileID: profileID).contains(account), let stored = try readCredential(account: account) {
            if stored.hasPrefix(Credentials.prefix) {
                return try JSONDecoder().decode(Credentials.self, from: Data(stored.dropFirst(Credentials.prefix.count).utf8))
            }
            return Credentials(key: stored)
        }
        let original = try? keychainAccount(for: profile.baseURL, profileID: profileID)
        guard original == account else { return Credentials() }
        let key = profileID == legacyKeychainProfileID ? try readCredential(account: legacyKeychainAccount) : nil
        return Credentials(key: key ?? "", headers: profile.customHeaders)
    }

    /// `nil` preserves the credential for this profile and origin; "" removes it.
    func save(configuration: AIConfiguration, apiKeyUpdate: String?) throws {
        try save(configuration: configuration, apiKeyUpdate: apiKeyUpdate, profileID: activeProfileID)
    }

    func save(configuration: AIConfiguration, apiKeyUpdate: String?, profileID: UUID) throws {
        guard let profileIndex = profiles.firstIndex(where: { $0.id == profileID }) else {
            throw AIServiceError.missingConfiguration
        }
        let existingProfile = profiles[profileIndex]
        var validated = configuration
        if let apiKeyUpdate { validated.apiKey = apiKeyUpdate }
        _ = try validated.endpointURL(requireAPIKey: false)
        _ = try validated.validatedHeaders()
        guard (1...600).contains(configuration.timeoutInterval) else { throw AIServiceError.invalidTimeout }
        guard configuration.maxOutputTokens.map({ $0 > 0 }) ?? true else { throw AIServiceError.invalidTokenLimit }
        let cleanBaseURL = configuration.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanModel = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let newAccount = try keychainAccount(for: cleanBaseURL, profileID: profileID)
        let key: String
        if let apiKeyUpdate {
            key = apiKeyUpdate.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            key = try credentials(for: cleanBaseURL, profileID: profileID).key.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        validated.apiKey = key
        _ = try validated.endpointURL(requireAPIKey: false)
        // Preserve both the legacy key and its headers at the original origin.
        // Do not touch Keychain during initialization or change its service name.
        let isLegacyProfile = profileID == legacyKeychainProfileID
        var replacesBlockedLegacyKey = false
        if isLegacyProfile {
            let oldKey: String?
            do {
                oldKey = try readCredential(account: legacyKeychainAccount)
            } catch AISettingsError.developmentCredentialMigrationRequired where apiKeyUpdate != nil {
                // 用户明确提供了替换值，允许在不读取旧 ACL 的情况下保存新来源。
                // 旧 Keychain 项保留不动，避免破坏正式版或后续手动导入。
                oldKey = nil
                replacesBlockedLegacyKey = true
            }
            let oldValues = Credentials(key: oldKey ?? "", headers: existingProfile.customHeaders)
            if oldKey != nil || !oldValues.headers.isEmpty {
                let oldAccount = try keychainAccount(for: existingProfile.baseURL, profileID: profileID)
                let data = try JSONEncoder().encode(oldValues)
                try storeCredential(Credentials.prefix + String(decoding: data, as: UTF8.self), account: oldAccount)
                recordKeychainAccount(oldAccount, profileID: profileID, isStored: true)
            }
            if oldKey != nil { try deleteCredential(account: legacyKeychainAccount) }
        }
        let values = Credentials(key: key, headers: configuration.customHeaders)
        let stored = !key.isEmpty || !values.headers.isEmpty
        let data = try JSONEncoder().encode(values)
        if stored || replacesBlockedLegacyKey || keychainAccounts(profileID: profileID).contains(newAccount) {
            try storeCredential(stored ? Credentials.prefix + String(decoding: data, as: UTF8.self) : "", account: newAccount)
            recordKeychainAccount(newAccount, profileID: profileID, isStored: stored)
        }
        // 新凭证/删除标记落盘成功后，才结束旧单配置迁移；失败可继续导入旧值。
        if isLegacyProfile {
            legacyKeychainProfileID = nil
            defaults.removeObject(forKey: Keys.legacyKeychainProfile)
        }
        var profile = AIProviderProfile(id: profileID, name: existingProfile.name, configuration: configuration)
        profile.baseURL = cleanBaseURL
        profile.model = cleanModel
        profiles[profileIndex] = profile
        persistProfiles()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func activateProfile(_ id: UUID) {
        guard profiles.contains(where: { $0.id == id }), activeProfileID != id else { return }
        activeProfileID = id
        defaults.set(id.uuidString, forKey: Keys.activeProfile)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    func addProfile(name: String) -> UUID {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = AIProviderProfile(name: cleanName.isEmpty ? String(localized: "New Profile") : cleanName,
                                        configuration: AIConfiguration(baseURL: "", model: "", apiKey: ""))
        profiles.append(profile)
        activeProfileID = profile.id
        persistProfiles()
        defaults.set(profile.id.uuidString, forKey: Keys.activeProfile)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
        return profile.id
    }

    func deleteActiveProfile() throws {
        try deleteProfile(activeProfileID)
    }

    func deleteProfile(_ id: UUID) throws {
        guard profiles.count > 1, profiles.contains(where: { $0.id == id }) else { return }
        for account in keychainAccounts(profileID: id) {
            try deleteCredential(account: account)
        }
        if id == legacyKeychainProfileID {
            try deleteCredential(account: legacyKeychainAccount)
            legacyKeychainProfileID = nil
            defaults.removeObject(forKey: Keys.legacyKeychainProfile)
        }
        defaults.removeObject(forKey: keychainAccountsKey(profileID: id))
        profiles.removeAll { $0.id == id }
        if activeProfileID == id { activeProfileID = profiles[0].id }
        persistProfiles()
        defaults.set(activeProfileID.uuidString, forKey: Keys.activeProfile)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    private func readCredential(account: String) throws -> String? {
        if case .loaded(let value) = credentialCache[account] { return value }
        let value = try keychain.readAPIKey(account: account)
        // 仅缓存成功读取（包括 nil）；拒绝授权等读取错误仍可重试。
        credentialCache[account] = .loaded(value)
        return value
    }

    private func storeCredential(_ value: String, account: String) throws {
        // 写入失败时也不保留可能已失效的值；成功后无需再次读取钥匙串。
        credentialCache.removeValue(forKey: account)
        try keychain.storeAPIKey(value, account: account)
        credentialCache[account] = .loaded(value.isEmpty ? nil : value)
    }

    private func deleteCredential(account: String) throws {
        credentialCache.removeValue(forKey: account)
        try keychain.deleteAPIKey(account: account)
        credentialCache[account] = .loaded(nil)
    }

    private func loadProfiles() {
        if let data = defaults.data(forKey: Keys.profiles),
           let saved = try? JSONDecoder().decode([AIProviderProfile].self, from: data), !saved.isEmpty {
            profiles = saved
            activeProfileID = UUID(uuidString: defaults.string(forKey: Keys.activeProfile) ?? "") ?? saved[0].id
            if !profiles.contains(where: { $0.id == activeProfileID }) { activeProfileID = profiles[0].id }
            return
        }
        let headers = (try? AIConfiguration.parseHeaders(defaults.string(forKey: Keys.customHeaders) ?? "")) ?? [:]
        let tokens = defaults.integer(forKey: Keys.maxOutputTokens)
        let configuration = AIConfiguration(
            baseURL: defaults.string(forKey: Keys.baseURL) ?? "",
            model: defaults.string(forKey: Keys.model) ?? "",
            apiKey: "",
            authentication: AIAuthentication(rawValue: defaults.string(forKey: Keys.authentication) ?? "") ?? .bearer,
            customHeaders: headers,
            allowsInsecureHTTP: defaults.bool(forKey: Keys.allowsInsecureHTTP),
            streaming: defaults.object(forKey: Keys.streaming) == nil ? true : defaults.bool(forKey: Keys.streaming),
            maxOutputTokens: tokens > 0 ? tokens : nil,
            tokenLimitField: AITokenLimitField(rawValue: defaults.string(forKey: Keys.tokenLimitField) ?? "") ?? .maxCompletionTokens,
            systemRole: AISystemRole(rawValue: defaults.string(forKey: Keys.systemRole) ?? "") ?? .system,
            timeoutInterval: defaults.double(forKey: Keys.timeoutInterval) > 0 ? defaults.double(forKey: Keys.timeoutInterval) : 120
        )
        var profile = AIProviderProfile(name: String(localized: "Default"), configuration: configuration)
        // Keep legacy headers until an explicit save can migrate them to Keychain.
        profile.customHeaders = headers
        profiles = [profile]
        activeProfileID = profile.id
        persistProfiles()
        defaults.set(profile.id.uuidString, forKey: Keys.activeProfile)
        if !profile.baseURL.isEmpty {
            legacyKeychainProfileID = profile.id
            defaults.set(profile.id.uuidString, forKey: Keys.legacyKeychainProfile)
        }
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Keys.profiles) }
    }

    private func keychainAccounts(profileID: UUID) -> [String] {
        defaults.stringArray(forKey: keychainAccountsKey(profileID: profileID)) ?? []
    }

    private func recordKeychainAccount(_ account: String, profileID: UUID, isStored: Bool) {
        var accounts = Set(keychainAccounts(profileID: profileID))
        if isStored {
            accounts.insert(account)
        } else {
            accounts.remove(account)
        }
        defaults.set(accounts.sorted(), forKey: keychainAccountsKey(profileID: profileID))
    }

    private func keychainAccountsKey(profileID: UUID) -> String {
        "aiNaming.keychainAccounts.\(profileID.uuidString)"
    }

    private func keychainAccount(for address: String, profileID: UUID) throws -> String {
        guard let components = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty else {
            throw AIServiceError.invalidEndpoint
        }
        let usesDefaultPort = (scheme == "https" && components.port == 443) || (scheme == "http" && components.port == 80)
        let port = components.port.flatMap { usesDefaultPort ? nil : $0 }.map { ":\($0)" } ?? ""
        return "ai-naming-api-key@\(profileID.uuidString):\(scheme)://\(host)\(port)"
    }

    private enum Keys {
        static let baseURL = "aiNaming.baseURL"
        static let model = "aiNaming.model"
        static let authentication = "aiNaming.authentication"
        static let customHeaders = "aiNaming.customHeaders"
        static let allowsInsecureHTTP = "aiNaming.allowsInsecureHTTP"
        static let streaming = "aiNaming.streaming"
        static let maxOutputTokens = "aiNaming.maxOutputTokens"
        static let tokenLimitField = "aiNaming.tokenLimitField"
        static let systemRole = "aiNaming.systemRole"
        static let timeoutInterval = "aiNaming.timeoutInterval"
        static let profiles = "aiNaming.profiles"
        static let activeProfile = "aiNaming.activeProfile"
        static let legacyKeychainProfile = "aiNaming.legacyKeychainProfile"
    }
}

@MainActor
protocol AICredentialStore {
    func readAPIKey(account: String) throws -> String?
    func storeAPIKey(_ value: String, account: String) throws
    func deleteAPIKey(account: String) throws
}

struct AIKeychain: AICredentialStore {
    var allowsUserInteraction = true
    let keychainService = (Bundle.main.bundleIdentifier ?? "com.baoxiaopai.LightAIBar") + ".ai-naming"

    func readAPIKey(account: String) throws -> String? {
        var query = keychainQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // Do not allow an untrusted old development ACL to display a password prompt
        // during send. Import is a separate, explicit user action.
        var previousKeychainInteraction = DarwinBoolean(true)
        if !allowsUserInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
            query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
            // Legacy macOS Keychain ACLs can use an authorization prompt that is
            // independent of LAContext. Suppress it for this synchronous read too.
            guard SecKeychainGetUserInteractionAllowed(&previousKeychainInteraction) == errSecSuccess,
                  SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else {
                throw AISettingsError.keychainReadFailed
            }
        }
        defer {
            if !allowsUserInteraction { SecKeychainSetUserInteractionAllowed(previousKeychainInteraction.boolValue) }
        }
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let data = result as? Data,
              let value = String(data: data, encoding: .utf8) else {
            throw AISettingsError.keychainReadFailed
        }
        return value
    }

    private func keychainQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
    }

    func storeAPIKey(_ value: String, account: String) throws {
        if value.isEmpty {
            try deleteAPIKey(account: account)
            return
        }
        let query = keychainQuery(account: account)
        let attributes = [kSecValueData as String: Data(value.utf8)]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = Data(value.utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw AISettingsError.keychainWriteFailed
            }
        } else if updateStatus != errSecSuccess {
            throw AISettingsError.keychainWriteFailed
        }
    }

    func deleteAPIKey(account: String) throws {
        let status = SecItemDelete(keychainQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AISettingsError.keychainWriteFailed
        }
    }

}

enum AISettingsError: LocalizedError, Equatable {
    case keychainReadFailed
    case keychainWriteFailed
    case developmentCredentialMigrationRequired
    case developmentCredentialReadFailed
    case developmentCredentialWriteFailed

    var errorDescription: String? {
        switch self {
        case .keychainReadFailed:
            String(localized: "Could not read the API key from Keychain. Unlock your Keychain and reopen AI settings.")
        case .keychainWriteFailed:
            String(localized: "Could not save the API key to Keychain. Your settings have not been saved.")
        case .developmentCredentialMigrationRequired:
            String(localized: "The old development credential needs migration. In AI settings, import it once (may ask for your Mac password), or re-enter the API key and headers and save. Future development builds will not need Keychain authorization.")
        case .developmentCredentialReadFailed:
            String(localized: "Could not read the private development credential file. Check its permissions, or replace the key and headers in AI settings.")
        case .developmentCredentialWriteFailed:
            String(localized: "Could not save the private development credential file. Check its directory permissions. Your settings have not been saved.")
        }
    }
}
