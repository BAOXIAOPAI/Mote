import Foundation
import CryptoKit
import Darwin

/// 本地编译只允许独立开发包使用私有文件；标记缺失时拒绝操作，绝不回退到 Keychain。
/// 正式版的编译、service/account 和安全策略保持不变。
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

    static func makeDefault(
        bundleID: String? = Bundle.main.bundleIdentifier,
        marker: String? = Bundle.main.object(forInfoDictionaryKey: "MoteCredentialStorage") as? String,
        applicationSupportDirectory: URL? = nil
    ) -> any AICredentialStore {
#if MOTE_LOCAL_DEVELOPMENT
        guard usesDevelopmentFile(bundleID: bundleID, marker: marker) else {
            return UnavailableDevelopmentCredentialStore()
        }
        let base = applicationSupportDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return AIDevelopmentCredentialStore(directory: base
            .appendingPathComponent(developmentBundleID, isDirectory: true)
            .appendingPathComponent("development-credentials", isDirectory: true))
#else
        return AIKeychain()
#endif
    }
}

@MainActor
struct UnavailableDevelopmentCredentialStore: AICredentialStore {
    func readAPIKey(account: String) throws -> String? { throw AISettingsError.developmentBundleInvalid }
    func storeAPIKey(_ value: String, account: String) throws { throw AISettingsError.developmentBundleInvalid }
    func deleteAPIKey(account: String) throws { throw AISettingsError.developmentBundleInvalid }
}

/// 仅访问用户私有目录（0700）中的文件（0600），不导入、不回退、不读写任何 Keychain。
/// 文件名只含 account 的哈希；兼容旧版 JSON 字符串和空字符串删除标记。
@MainActor
final class AIDevelopmentCredentialStore: AICredentialStore {
    let directory: URL

    init(directory: URL) { self.directory = directory }

    func readAPIKey(account: String) throws -> String? {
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
            let value = try JSONDecoder().decode(String.self, from: handle.readToEnd() ?? Data())
            return value.isEmpty ? nil : value
        } catch {
            throw AISettingsError.developmentCredentialReadFailed
        }
    }

    func deleteAPIKey(account: String) throws {
        try storeAPIKey("", account: account)
    }

    private func filename(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func openDirectory() throws -> Int32 {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw AISettingsError.developmentCredentialWriteFailed
        }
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
