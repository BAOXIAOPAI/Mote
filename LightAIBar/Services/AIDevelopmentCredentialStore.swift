import Foundation
import CryptoKit
import Darwin

/// 仅 build-local.py 的独立开发包启用。正式版无论如何签名都继续使用 Keychain。
@MainActor
enum AICredentialStoreFactory {
    static let developmentBundleID = "com.baoxiaopai.LightAIBar.dev"
    static let storageMarker = "private-development-file-v1"

    static func usesDevelopmentFile(bundleID: String?, marker: String?) -> Bool {
#if MOTE_LOCAL_DEVELOPMENT
        bundleID == developmentBundleID && marker == storageMarker
#else
        false
#endif
    }

    static func makeDefault() -> any AICredentialStore {
        guard usesDevelopmentFile(bundleID: Bundle.main.bundleIdentifier,
                                 marker: Bundle.main.object(forInfoDictionaryKey: "MoteCredentialStorage") as? String) else {
            return AIKeychain()
        }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent(developmentBundleID, isDirectory: true)
            .appendingPathComponent("development-credentials", isDirectory: true)
        return AIDevelopmentCredentialStore(directory: directory,
            legacy: AIKeychain(allowsUserInteraction: false), interactiveLegacy: AIKeychain())
    }
}

/// 开发凭证明文只保存在用户私有目录（0700）内的文件（0600），不进入 app/work/偏好设置。
/// 文件名只含 account 的哈希；空字符串是删除标记，防止重新导入已删除的旧凭证。
/// 旧 Keychain 只读、不改 ACL、不删除；普通读取严禁弹窗，显式导入才允许一次授权。
@MainActor
final class AIDevelopmentCredentialStore: AICredentialStore {
    let directory: URL
    private let legacy: any AICredentialStore
    private let interactiveLegacy: any AICredentialStore

    init(directory: URL, legacy: any AICredentialStore, interactiveLegacy: any AICredentialStore) {
        self.directory = directory
        self.legacy = legacy
        self.interactiveLegacy = interactiveLegacy
    }

    func readAPIKey(account: String) throws -> String? {
        if let value = try readLocal(account: account) { return value.isEmpty ? nil : value }
        let value: String?
        do {
            value = try legacy.readAPIKey(account: account)
        } catch {
            throw AISettingsError.developmentCredentialMigrationRequired
        }
        // 先持久化再返回；下一进程/下一次打包不会再访问此 Keychain item。
        try storeAPIKey(value ?? "", account: account)
        return value
    }

    func importLegacyCredential(account: String) throws {
        // 不覆盖已经保存或明确删除的开发凭证。
        guard try readLocal(account: account) == nil else { return }
        let value = try interactiveLegacy.readAPIKey(account: account)
        try storeAPIKey(value ?? "", account: account)
    }

    func deleteAPIKey(account: String) throws {
        try storeAPIKey("", account: account)
    }

    private func filename(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func openDirectory() throws -> Int32 {
        let fm = FileManager.default
        try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else {
            throw AISettingsError.developmentCredentialWriteFailed
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw AISettingsError.developmentCredentialWriteFailed }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            close(fd)
            throw AISettingsError.developmentCredentialWriteFailed
        }
        do {
            var url = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch {
            close(fd)
            throw AISettingsError.developmentCredentialWriteFailed
        }
        return fd
    }

    private func readLocal(account: String) throws -> String? {
        let directoryFD = try openDirectory()
        defer { close(directoryFD) }
        let fd = openat(directoryFD, filename(account), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw AISettingsError.developmentCredentialReadFailed }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1 else {
            throw AISettingsError.developmentCredentialReadFailed
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            return try JSONDecoder().decode(String.self, from: handle.readToEnd() ?? Data())
        } catch {
            throw AISettingsError.developmentCredentialReadFailed
        }
    }

    func storeAPIKey(_ value: String, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let directoryFD = try openDirectory()
        defer { close(directoryFD) }
        let temporary = ".\(UUID().uuidString).tmp"
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AISettingsError.developmentCredentialWriteFailed }
        defer {
            close(fd)
            unlinkat(directoryFD, temporary, 0)
        }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw AISettingsError.developmentCredentialWriteFailed }
                offset += written
            }
        }
        guard fsync(fd) == 0, renameat(directoryFD, temporary, directoryFD, filename(account)) == 0 else {
            throw AISettingsError.developmentCredentialWriteFailed
        }
    }
}
