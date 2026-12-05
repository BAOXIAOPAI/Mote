import AppKit
import Foundation
import Darwin
import Testing
@testable import LightAIBar

@MainActor
private final class LegacyDevelopmentCredentials: AICredentialStore {
    var values: [String: String] = [:]
    var reads: [String] = []
    var deny = false
    func readAPIKey(account: String) throws -> String? {
        reads.append(account)
        if deny { throw AISettingsError.keychainReadFailed }
        return values[account]
    }
    func storeAPIKey(_ value: String, account: String) throws { Issue.record("Must not change old Keychain") }
    func deleteAPIKey(account: String) throws { Issue.record("Must not delete old Keychain") }
}

@Suite(.serialized)
@MainActor
struct AIDevelopmentCredentialStoreTests {
    @MainActor
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = "AIDevelopmentCredentialStoreTests.\(UUID())"
        let legacy = LegacyDevelopmentCredentials()
        let interactive = LegacyDevelopmentCredentials()
        var directory: URL { root.appendingPathComponent("development-credentials") }
        var defaults: UserDefaults { UserDefaults(suiteName: domain)! }
        func store() -> AIDevelopmentCredentialStore {
            AIDevelopmentCredentialStore(directory: directory, legacy: legacy, interactiveLegacy: interactive)
        }
        func cleanUp() {
            try? FileManager.default.removeItem(at: root)
            defaults.removePersistentDomain(forName: domain)
        }
    }

    @Test func productionAndUnmarkedBundlesNeverOptIntoFileStorage() {
        for id in [nil, "com.baoxiaopai.LightAIBar", "com.example.Other.dev"] {
            #expect(!AICredentialStoreFactory.usesDevelopmentFile(bundleID: id, marker: AICredentialStoreFactory.storageMarker))
        }
        for marker in [nil, "", "incorrect"] {
            #expect(!AICredentialStoreFactory.usesDevelopmentFile(bundleID: AICredentialStoreFactory.developmentBundleID, marker: marker))
        }
        // 测试宿主没有开发包标记，不能误用用户的凭证文件。
        #expect(AICredentialStoreFactory.makeDefault() is AIKeychain)
    }

    @Test func realFilesPersistAcrossNewInstancesWithPrivateModesAndNoSecretsInNames() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let account = "profile-A:https://example.invalid"
        let store = f.store()
        try store.storeAPIKey("fixture-key-and-header", account: account)
        f.legacy.deny = true // 模拟新 CDHash 已不受旧 ACL 信任。
        #expect(try f.store().readAPIKey(account: account) == "fixture-key-and-header")
        #expect(f.legacy.reads.isEmpty)
        let files = try FileManager.default.contentsOfDirectory(at: f.directory, includingPropertiesForKeys: nil)
        #expect(files.count == 1)
        #expect(files[0].lastPathComponent.count == 69)
        #expect(!files[0].lastPathComponent.contains("profile"))
        let dirAttrs = try FileManager.default.attributesOfItem(atPath: f.directory.path)
        let fileAttrs = try FileManager.default.attributesOfItem(atPath: files[0].path)
        #expect((dirAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((fileAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try f.directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try store.storeAPIKey("updated", account: account)
        #expect(try f.store().readAPIKey(account: account) == "updated")
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.directory.path).count == 1)
    }

    @Test func silentMigrationPersistsKeyAndHeadersAndNeverChangesOldItem() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let value = AISettings.Credentials.prefix + String(decoding: try JSONEncoder().encode(
            AISettings.Credentials(key: "fixture-key", headers: ["X-Tenant": "fixture-header"])), as: UTF8.self)
        f.legacy.values["account"] = value
        #expect(try f.store().readAPIKey(account: "account") == value)
        f.legacy.deny = true
        #expect(try f.store().readAPIKey(account: "account") == value)
        #expect(f.legacy.reads == ["account"])
        #expect(f.interactive.reads.isEmpty)
        #expect(f.legacy.values["account"] == value)
    }

    @Test func deniedMigrationDoesNotPromptOrBecomeMissingAndExplicitImportIsOneTime() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        f.legacy.deny = true
        for _ in 0..<3 {
            #expect(throws: AISettingsError.developmentCredentialMigrationRequired) {
                try f.store().readAPIKey(account: "account")
            }
        }
        #expect(f.interactive.reads.isEmpty)
        f.interactive.values["account"] = "fixture-imported"
        try f.store().importLegacyCredential(account: "account")
        try f.store().importLegacyCredential(account: "account")
        #expect(try f.store().readAPIKey(account: "account") == "fixture-imported")
        #expect(f.interactive.reads == ["account"])
    }

    @Test func deletionsAndMissingItemsCannotResurrectOldSecretsAfterRelaunch() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        f.legacy.values["deleted"] = "old-fixture"
        try f.store().deleteAPIKey(account: "deleted")
        #expect(try f.store().readAPIKey(account: "deleted") == nil)
        try f.store().importLegacyCredential(account: "deleted")
        #expect(f.interactive.reads.isEmpty)
        #expect(try f.store().readAPIKey(account: "missing") == nil)
        f.legacy.deny = true
        #expect(try f.store().readAPIKey(account: "missing") == nil)
        #expect(f.legacy.reads == ["missing"])
        #expect(f.legacy.values["deleted"] == "old-fixture")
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
        // 写入以 rename 替换链接，不追随链接覆盖其他文件。
        try store.storeAPIKey("replacement", account: "account")
        #expect(try String(contentsOf: outside, encoding: .utf8) == "\"outside-fixture\"")
        #expect(try f.store().readAPIKey(account: "account") == "replacement")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.directory.path)
        #expect(throws: AISettingsError.developmentCredentialWriteFailed) { try store.readAPIKey(account: "account") }
        #expect(f.legacy.reads.isEmpty)
    }

    @Test func writeFailureDoesNotReturnOrCacheUnpersistedMigratedCredential() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        f.legacy.values["account"] = "fixture"
        try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.directory.path)
        #expect(throws: AISettingsError.developmentCredentialWriteFailed) { try f.store().readAPIKey(account: "account") }
        #expect(f.legacy.reads.isEmpty)
    }

    @Test func profilesOriginsAndHeadersStayCompatibleAcrossRelaunchAndDeletion() throws {
        let f = Fixture()
        defer { f.cleanUp() }
        let original = AISettings(defaults: f.defaults, keychain: f.store())
        let first = original.activeProfileID
        let config = AIConfiguration(baseURL: "https://example.invalid/v1", model: "fixture-model", apiKey: "",
                                     customHeaders: ["X-Tenant": "fixture-header"])
        try original.save(configuration: config, apiKeyUpdate: "fixture-key")
        let other = AIConfiguration(baseURL: "https://other.invalid/v1", model: "other-model", apiKey: "")
        try original.save(configuration: other, apiKeyUpdate: "other-fixture")
        let second = original.addProfile(name: "Second")
        try original.save(configuration: config, apiKeyUpdate: "second-fixture")
        f.legacy.deny = true
        let restored = AISettings(defaults: f.defaults, keychain: f.store())
        #expect(restored.activeProfileID == second)
        #expect(try restored.configuration().apiKey == "second-fixture")
        #expect(try restored.configuration(profileID: first).apiKey == "other-fixture")
        #expect(try restored.credentials(for: config.baseURL, profileID: first).headers == config.customHeaders)
        try restored.deleteProfile(first)
        #expect(try AISettings(defaults: f.defaults, keychain: f.store()).configuration().apiKey == "second-fixture")
        #expect(!String(decoding: f.defaults.data(forKey: "aiNaming.profiles")!, as: UTF8.self).contains("fixture-key"))
    }

    @Test(arguments: [false, true], [false, true])
    func settingsUICanReplaceBlockedLegacyCredentialWithoutAuthorization(legacySingleKey: Bool, remove: Bool) throws {
        _ = NSApplication.shared
        let f = Fixture()
        defer { f.cleanUp() }
        let config = AIConfiguration(baseURL: "https://example.invalid/v1", model: "m", apiKey: "", authentication: .none)
        let profile = AIProviderProfile(name: "Existing", configuration: config)
        f.defaults.set(try JSONEncoder().encode([profile]), forKey: "aiNaming.profiles")
        f.defaults.set(profile.id.uuidString, forKey: "aiNaming.activeProfile")
        f.defaults.set(["ai-naming-api-key@\(profile.id.uuidString):https://example.invalid"],
                       forKey: "aiNaming.keychainAccounts.\(profile.id.uuidString)")
        if legacySingleKey {
            f.defaults.removeObject(forKey: "aiNaming.profiles")
            f.defaults.set(config.baseURL, forKey: "aiNaming.baseURL")
            f.defaults.set(config.model, forKey: "aiNaming.model")
            f.defaults.set("none", forKey: "aiNaming.authentication")
        }
        f.legacy.deny = true
        let settings = AISettings(defaults: f.defaults, keychain: f.store())
        #expect(throws: AISettingsError.developmentCredentialMigrationRequired) { try settings.configuration() }
        let controller = AISettingsViewController(settings: settings)
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap { descendants($0) } }
        let controls = descendants(controller.view)
        if remove {
            let button = try #require(controls.compactMap { $0 as? NSButton }.first {
                $0.title == String(localized: "Remove saved key")
            })
            #expect(button.isEnabled)
            button.performClick(nil)
        } else {
            let field = try #require(controls.compactMap { $0 as? NSSecureTextField }.first)
            field.stringValue = "new-fixture"
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        let save = try #require(controls.compactMap { $0 as? NSButton }.first { $0.title == String(localized: "Save") })
        save.performClick(nil)
        #expect(try settings.configuration().apiKey == (remove ? "" : "new-fixture"))
        #expect(try AISettings(defaults: f.defaults, keychain: f.store()).configuration().apiKey == (remove ? "" : "new-fixture"))
        #expect(f.interactive.reads.isEmpty)
    }
}
