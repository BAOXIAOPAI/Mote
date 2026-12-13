import AppKit
import Foundation
import Darwin
import Testing
@testable import Mote

@Suite(.serialized)
@MainActor
struct AIDevelopmentCredentialStoreTests {
    @MainActor
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = "AIDevelopmentCredentialStoreTests.\(UUID())"
        var directory: URL { root.appendingPathComponent("development-credentials") }
        var defaults: UserDefaults { UserDefaults(suiteName: domain)! }
        func store() -> AIDevelopmentCredentialStore { AIDevelopmentCredentialStore(directory: directory) }
        func settings() -> AISettings { AISettings(defaults: defaults, keychain: store()) }
        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: domain)
        }
    }

    private let config = AIConfiguration(baseURL: "https://example.invalid/v1", model: "fixture-model", apiKey: "")

    @Test func factoryFailsClosedForMispackagedLocalBuildsAndKeepsReleaseIsolated() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        #expect(AICredentialStoreFactory.developmentBundleID == "com.baoxiaopai.Mote.dev")
        let isLocal = AICredentialStoreFactory.usesDevelopmentFile(
            bundleID: AICredentialStoreFactory.developmentBundleID, marker: AICredentialStoreFactory.storageMarker)
        for id in [nil, "com.baoxiaopai.Mote", "com.example.Other.dev"] {
            #expect(!AICredentialStoreFactory.usesDevelopmentFile(bundleID: id, marker: AICredentialStoreFactory.storageMarker))
            let store = AICredentialStoreFactory.makeDefault(bundleID: id, marker: AICredentialStoreFactory.storageMarker,
                                                            applicationSupportDirectory: f.root)
            if isLocal {
                #expect(store is UnavailableDevelopmentCredentialStore)
                #expect(throws: AISettingsError.developmentBundleInvalid) { try store.readAPIKey(account: "fixture") }
                #expect(throws: AISettingsError.developmentBundleInvalid) { try store.storeAPIKey("fixture", account: "fixture") }
            } else { #expect(store is AIKeychain) } // 正式编译只检查类型，不触碰用户 Keychain。
        }
        for marker in [nil, "", "incorrect"] {
            let store = AICredentialStoreFactory.makeDefault(bundleID: AICredentialStoreFactory.developmentBundleID,
                                                            marker: marker, applicationSupportDirectory: f.root)
            #expect(isLocal ? store is UnavailableDevelopmentCredentialStore : store is AIKeychain)
        }
        let store = AICredentialStoreFactory.makeDefault(bundleID: AICredentialStoreFactory.developmentBundleID,
            marker: AICredentialStoreFactory.storageMarker, applicationSupportDirectory: f.root)
        #expect(isLocal ? store is AIDevelopmentCredentialStore : store is AIKeychain)
    }

    @Test func filesPersistAcrossInstancesWithPrivateModesAndNoSecretsInNames() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let store = f.store()
        #expect(try store.readAPIKey(account: "missing") == nil)
        try store.storeAPIKey("fixture-key-and-header", account: "profile-A:https://example.invalid")
        #expect(try f.store().readAPIKey(account: "profile-A:https://example.invalid") == "fixture-key-and-header")
        let files = try FileManager.default.contentsOfDirectory(at: f.directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        #expect(files[0].lastPathComponent.count == 69)
        #expect(!files[0].lastPathComponent.contains("profile"))
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: f.directory.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: files[0].path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try f.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try store.deleteAPIKey(account: "profile-A:https://example.invalid")
        #expect(try f.store().readAPIKey(account: "profile-A:https://example.invalid") == nil)
        try store.storeAPIKey("replacement", account: "profile-A:https://example.invalid")
        #expect(try f.store().readAPIKey(account: "profile-A:https://example.invalid") == "replacement")
    }

    @Test func unsafeDirectoryAndSymlinkOrReadableCredentialFailClosed() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let store = f.store()
        try store.storeAPIKey("fixture", account: "account")
        let file = try #require(FileManager.default.contentsOfDirectory(at: f.directory, includingPropertiesForKeys: nil).first)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        #expect(throws: AISettingsError.developmentCredentialReadFailed) { try store.readAPIKey(account: "account") }
        try FileManager.default.removeItem(at: file)
        let outside = f.root.appendingPathComponent("outside")
        try Data("\"outside-fixture\"".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: outside)
        #expect(throws: AISettingsError.developmentCredentialReadFailed) { try store.readAPIKey(account: "account") }
        try store.storeAPIKey("replacement", account: "account")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "\"outside-fixture\"")
        #expect(try f.store().readAPIKey(account: "account") == "replacement")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.directory.path)
        #expect(throws: AISettingsError.developmentCredentialWriteFailed) { try store.readAPIKey(account: "account") }
    }

    @Test func profilesOriginsAndHeadersStayIsolatedAcrossRelaunchAndDeletion() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let original = f.settings()
        let first = original.activeProfileID
        var withHeaders = config
        withHeaders.customHeaders = ["X-Tenant": "fixture-header"]
        try original.save(configuration: withHeaders, apiKeyUpdate: "fixture-key")
        let other = AIConfiguration(baseURL: "https://other.invalid/v1", model: "other-model", apiKey: "")
        try original.save(configuration: other, apiKeyUpdate: "other-fixture")
        let second = original.addProfile(name: "Second")
        try original.save(configuration: config, apiKeyUpdate: "second-fixture")
        let restored = f.settings()
        #expect(restored.activeProfileID == second)
        #expect(try restored.configuration().apiKey == "second-fixture")
        #expect(try restored.configuration(profileID: first).apiKey == "other-fixture")
        #expect(try restored.credentials(for: config.baseURL, profileID: first).headers == withHeaders.customHeaders)
        try restored.deleteProfile(first)
        #expect(try f.settings().configuration().apiKey == "second-fixture")
        #expect(!String(decoding: f.defaults.data(forKey: "aiNaming.profiles")!, as: UTF8.self).contains("fixture-key"))
    }

    @Test(arguments: [false, true])
    func staleLegacyMetadataAndMissingLocalFilesDoNotBlockNewKey(legacySingleKey: Bool) throws {
        let f = Fixture()
        defer { f.cleanUp() }
        if legacySingleKey {
            f.defaults.set(config.baseURL, forKey: "aiNaming.baseURL")
            f.defaults.set(config.model, forKey: "aiNaming.model")
        } else {
            let profile = AIProviderProfile(name: "Existing", configuration: config)
            f.defaults.set(try JSONEncoder().encode([profile]), forKey: "aiNaming.profiles")
            f.defaults.set(["ai-naming-api-key@\(profile.id.uuidString):https://example.invalid"],
                           forKey: "aiNaming.keychainAccounts.\(profile.id.uuidString)")
        }
        let settings = f.settings()
        #expect(throws: AIServiceError.missingConfiguration) { try settings.configuration() }
        try settings.save(configuration: config, apiKeyUpdate: "fixture-key")
        #expect(try settings.configuration().apiKey == "fixture-key")
        #expect(try f.settings().configuration().apiKey == "fixture-key")
    }

    @Test func failedWriteDoesNotPublishNewProfileOrCacheUncommittedKey() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let settings = f.settings()
        try settings.save(configuration: config, apiKeyUpdate: "fixture-key")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.directory.path)
        var edited = config
        edited.streaming = false
        #expect(throws: AISettingsError.developmentCredentialWriteFailed) {
            try settings.save(configuration: edited, apiKeyUpdate: "not-saved")
        }
        #expect(settings.profiles[0].streaming)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.directory.path)
        #expect(try settings.configuration().apiKey == "fixture-key")
        #expect(try f.settings().configuration().apiKey == "fixture-key")
    }

    @Test func settingsFirstSaveReopenAndRestartSendThroughRealTransport() async throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.cleanUp() }
        let settings = f.settings()
        let controller = AISettingsViewController(settings: settings)
        let controls = descendants(controller.view)
        let endpoint = try #require(controls.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "https://api.example.com/v1" })
        endpoint.stringValue = " \nhttps://example.invalid/v1 \n"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: endpoint))
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: endpoint))
        let model = try #require(controls.compactMap { $0 as? NSTextField }.first { $0.placeholderString == String(localized: "Model ID or deployment name") })
        model.stringValue = config.model
        let key = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
        key.stringValue = "fixture-key"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        save.performClick(nil)
        #expect(try settings.configuration().apiKey == "fixture-key")
        #expect(key.stringValue.isEmpty)
        let reopened = AISettingsViewController(settings: settings)
        let reopenedKey = try #require(descendants(reopened.view).compactMap { $0 as? NSSecureTextField }.first)
        #expect(reopenedKey.stringValue.isEmpty)
        #expect(reopenedKey.placeholderString == String(localized: "Saved key in private development file"))
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.protocolClasses = [DevelopmentCredentialURLProtocol.self]
        let urlSession = URLSession(configuration: sessionConfiguration)
        defer { urlSession.invalidateAndCancel() }
        let service = AIChatService(session: urlSession)
        // 同进程缓存和新实例磁盘读取均走完整请求构建、鉴权头和响应解析。
        for instance in [settings, f.settings()] {
            let answer = try await service.reply(to: [.init(role: "user", content: "local fixture")], configuration: instance.configuration())
            #expect(answer == "OK")
            let snapshot = AITranslationEngine.ProfileSnapshot(settings: instance, pinnedID: nil)
            #expect(try snapshot.resolve(in: instance).apiKey == "fixture-key")
        }
    }

    @Test func blankReplacementPreservesSavedKeyAndTypingNewKeyCancelsRemoval() throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.cleanUp() }
        let settings = f.settings()
        try settings.save(configuration: config, apiKeyUpdate: "fixture-key")
        let controller = AISettingsViewController(settings: settings)
        let controls = descendants(controller.view)
        let key = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        for value in ["replacement", "", " \n"] {
            key.stringValue = value
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        }
        save.performClick(nil)
        #expect(try f.settings().configuration().apiKey == "fixture-key")
        let remove = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Remove saved key") })
        remove.performClick(nil)
        key.stringValue = "new-fixture"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        #expect(remove.state == .off)
        save.performClick(nil)
        #expect(try f.settings().configuration().apiKey == "new-fixture")
        remove.performClick(nil)
        save.performClick(nil)
        #expect(throws: AIServiceError.missingConfiguration) { try settings.configuration() }
        #expect(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue == String(localized: "Saved without an API key. Enter a key before sending with this profile.") })
    }

    @Test func firstRemoteSaveWithoutKeyIsNotReportedAsSuccessAndCorruptFileCanBeReplaced() throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.cleanUp() }
        let settings = f.settings()
        try settings.save(configuration: config, apiKeyUpdate: nil) // 允许存未完成草稿的底层 API。
        let controller = AISettingsViewController(settings: settings)
        let controls = descendants(controller.view)
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        save.performClick(nil)
        #expect(controls.compactMap { $0 as? NSTextField }.contains { $0.stringValue == AIServiceError.missingConfiguration.localizedDescription })
        try settings.save(configuration: config, apiKeyUpdate: "fixture-key")
        let file = try #require(FileManager.default.contentsOfDirectory(at: f.directory, includingPropertiesForKeys: nil).first)
        try Data("broken-json".utf8).write(to: file)
        let restarted = f.settings()
        #expect(throws: AISettingsError.developmentCredentialReadFailed) { try restarted.configuration() }
        let repair = AISettingsViewController(settings: restarted)
        let repairControls = descendants(repair.view)
        let key = try #require(repairControls.compactMap { $0 as? NSSecureTextField }.first)
        key.stringValue = "replacement"
        repair.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        try #require(repairControls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") }).performClick(nil)
        #expect(try f.settings().configuration().apiKey == "replacement")
    }

    @Test func typedKeyIsSavedWithoutEditCallbackAndNeverSilentlyDropped() throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.cleanUp() }
        let settings = f.settings()
        try settings.save(configuration: config, apiKeyUpdate: "fixture-key")
        let controller = AISettingsViewController(settings: settings)
        let controls = descendants(controller.view)
        let endpoint = try #require(controls.compactMap { $0 as? NSTextField }.first { $0.placeholderString == "https://api.example.com/v1" })
        let key = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        let status = controls.compactMap { $0 as? NSTextField }

        // 粘贴、自动填充和辅助功能写入不一定触发 controlTextDidChange；保存必须以输入框内容为准。
        key.stringValue = " pasted-fixture \n"
        save.performClick(nil)
        #expect(try f.settings().configuration().apiKey == "pasted-fixture")
        #expect(key.stringValue.isEmpty)

        // 换了服务地址后留下的旧密钥不能被悄悄丢弃，也不能存到新地址上。
        key.stringValue = "old-origin-fixture"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        endpoint.stringValue = "https://other.invalid/v1"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: endpoint))
        controller.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: endpoint))
        #expect(key.stringValue == "old-origin-fixture")
        save.performClick(nil)
        #expect(status.contains { $0.stringValue == AISettingsError.apiKeyOriginMismatch.localizedDescription })
        #expect(try f.settings().configuration().baseURL == config.baseURL)
        #expect(try f.settings().configuration().apiKey == "pasted-fixture")

        // 用户清空输入框后保存会被拒绝并说明原因；旧地址和旧密钥都不受影响。
        key.stringValue = ""
        save.performClick(nil)
        #expect(status.contains { $0.stringValue == AIServiceError.missingConfiguration.localizedDescription })
        #expect(try f.settings().configuration().baseURL == config.baseURL)
        #expect(try f.settings().configuration().apiKey == "pasted-fixture")

        // 为新地址重新键入密钥（真实键入会记录新的来源）后即可保存并用于发送。
        key.stringValue = "other-origin-fixture"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: key))
        save.performClick(nil)
        #expect(try f.settings().configuration().baseURL == "https://other.invalid/v1")
        #expect(try f.settings().configuration().apiKey == "other-origin-fixture")
        #expect(try f.settings().credentials(for: config.baseURL, profileID: settings.activeProfileID).key == "pasted-fixture")
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
}

private final class DevelopmentCredentialURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        #expect(request.url?.host == "example.invalid")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        #expect(request.httpMethod == "POST")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"choices":[{"message":{"content":"OK"},"finish_reason":"stop"}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
