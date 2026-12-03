import AppKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// 独立的附件底层能力，不引用聊天服务、视图、SwiftData 或第三方库。
/// 所有解析和文件操作均隔离在此 actor；不会在 MainActor 上执行图片压缩或 PDF 解析。
actor ChatAttachmentProcessor {
    /// 20 MiB；读取前检查大小，并在分块读取时再次限流，避免文件增长绕过检查。
    static let maximumFileByteCount = 20 * 1_024 * 1_024
    static let maximumImageDimension = 2_048
    static let maximumThumbnailDimension = 256
    static let jpegQuality = 0.82

    nonisolated let storageDirectory: URL
    nonisolated private let applicationSupportDirectory: URL

    /// 可注入 Application Support 根目录，供单元测试隔离磁盘写入。
    /// 默认与宿主的发布 / dev bundle ID 一致，不会写入原 LingoBar 的目录。
    init(applicationSupportDirectory: URL? = nil, bundleIdentifier: String? = nil) throws {
        let bundleID = bundleIdentifier ?? Bundle.main.bundleIdentifier ?? "com.baoxiaopai.LightAIBar"
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !bundleID.isEmpty, bundleID != ".", bundleID != "..", bundleID.utf8.count <= 255,
              bundleID.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw ChatAttachmentError.unsafeStoragePath
        }
        let base: URL
        if let applicationSupportDirectory {
            base = applicationSupportDirectory
        } else {
            guard let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
                throw ChatAttachmentError.storageFailed
            }
            base = directory
        }
        guard base.isFileURL else { throw ChatAttachmentError.invalidFileURL }
        let canonicalBase = base.standardizedFileURL.resolvingSymlinksInPath()
        self.applicationSupportDirectory = canonicalBase
        storageDirectory = canonicalBase.appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("chat-attachments", isDirectory: true)
    }

    // MARK: - 读取与处理（不自动落盘）

    /// 图片取首帧 / HEIF 主图；文本及代码只接受严格 UTF-8；PDF 尊重复制权限。
    func processFile(at url: URL) throws -> ChatAttachment {
        try Task.checkCancellation()
        guard url.isFileURL else { throw ChatAttachmentError.invalidFileURL }
        guard let type = ChatAttachmentType.detect(fileName: url.lastPathComponent) else {
            throw ChatAttachmentError.unsupportedFileType
        }
        let scopedAccess = url.startAccessingSecurityScopedResource()
        defer { if scopedAccess { url.stopAccessingSecurityScopedResource() } }
        let data = try readBoundedFile(at: url)
        let fileName = url.lastPathComponent
        switch type {
        case .image:
            return .image(try processImage(data: data, fileName: fileName))
        case .text, .code:
            let text = try decodeText(data)
            return .file(ChatFileAttachment(id: UUID(), fileName: fileName,
                kind: type == .text ? .text : .code, data: data, text: text, pageCount: nil))
        case .pdf:
            let result = try extractPDF(data)
            return .file(ChatFileAttachment(id: UUID(), fileName: fileName,
                kind: .pdf, data: data, text: result.text, pageCount: result.pageCount))
        }
    }

    /// 同时支持剪贴板 / 拖放提供的图片数据，不要求先生成临时文件。
    func processImage(data: Data, fileName: String = "image") throws -> ChatImageAttachment {
        try Task.checkCancellation()
        guard data.count <= Self.maximumFileByteCount else { throw ChatAttachmentError.fileTooLarge }
        return try autoreleasepool {
            guard let source = CGImageSourceCreateWithData(data as CFData,
                    [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) > 0,
                  let identifier = CGImageSourceGetType(source),
                  let type = UTType(identifier as String), type.conforms(to: .image) else {
                throw ChatAttachmentError.invalidImage
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            let image = try downsample(source, index: index, maximumDimension: Self.maximumImageDimension)
            try Task.checkCancellation()
            let encoded = try encodeImage(image)
            let thumbnail = try downsample(source, index: index, maximumDimension: Self.maximumThumbnailDimension)
            guard let thumbnailData = NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:]) else {
                throw ChatAttachmentError.imageEncodingFailed
            }
            try Task.checkCancellation()
            return ChatImageAttachment(id: UUID(), fileName: fileName, originalByteCount: data.count,
                data: encoded.data, format: encoded.format, pixelWidth: image.width, pixelHeight: image.height,
                thumbnailData: thumbnailData)
        }
    }

    private func downsample(_ source: CGImageSource, index: Int, maximumDimension: Int) throws -> CGImage {
        // 从源直接降采样，处理 EXIF 方向，且不信任文件自带的低清缩略图。
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
              image.width > 0, image.height > 0,
              image.width <= maximumDimension, image.height <= maximumDimension else {
            throw ChatAttachmentError.invalidImage
        }
        return image
    }

    private func encodeImage(_ image: CGImage) throws -> (data: Data, format: ChatAttachmentImageFormat) {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw ChatAttachmentError.imageEncodingFailed
        }
        // 透明图片保持 PNG。对不透明图片择优：照片通常选 JPEG，平色截图通常选无损 PNG。
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: hasAlpha = true
        default: hasAlpha = false
        }
        if !hasAlpha, let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: Self.jpegQuality]),
           jpeg.count < png.count {
            return (jpeg, .jpeg)
        }
        return (png, .png)
    }

    private func readBoundedFile(at url: URL) throws -> Data {
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw ChatAttachmentError.notRegularFile }
            guard (values.fileSize ?? 0) <= Self.maximumFileByteCount else { throw ChatAttachmentError.fileTooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            data.reserveCapacity(min(values.fileSize ?? 0, Self.maximumFileByteCount))
            while true {
                try Task.checkCancellation()
                let remaining = Self.maximumFileByteCount + 1 - data.count
                guard let chunk = try handle.read(upToCount: min(65_536, remaining)), !chunk.isEmpty else { break }
                data.append(chunk)
                guard data.count <= Self.maximumFileByteCount else { throw ChatAttachmentError.fileTooLarge }
            }
            return data
        } catch let error as ChatAttachmentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ChatAttachmentError.unreadableFile
        }
    }

    private func decodeText(_ data: Data) throws -> String {
        // 即使文件扩展名为 .txt，也拒绝 NUL、其他二进制控制字节及伪装的常见容器。
        let binaryPrefixes: [[UInt8]] = [Array("%PDF-".utf8), Array("bplist00".utf8), Array("GIF87a".utf8), Array("GIF89a".utf8)]
        guard !binaryPrefixes.contains(where: { data.starts(with: $0) }),
              !data.contains(where: { $0 < 0x20 && $0 != 9 && $0 != 10 && $0 != 12 && $0 != 13 || $0 == 0x7F }) else {
            throw ChatAttachmentError.binaryFile
        }
        guard var text = String(data: data, encoding: .utf8) else { throw ChatAttachmentError.invalidUTF8 }
        guard !text.unicodeScalars.contains(where: { (0x80...0x9F).contains($0.value) }) else {
            throw ChatAttachmentError.binaryFile
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return text
    }

    private func extractPDF(_ data: Data) throws -> (text: String, pageCount: Int) {
        try autoreleasepool {
            guard let document = PDFDocument(data: data) else { throw ChatAttachmentError.invalidPDF }
            guard !document.isLocked else { throw ChatAttachmentError.lockedPDF }
            guard document.allowsCopying else { throw ChatAttachmentError.pdfCopyingNotAllowed }
            let count = document.pageCount
            guard count > 0 else { throw ChatAttachmentError.invalidPDF }
            var pages: [String] = []
            var byteCount = 0
            for index in 0..<count {
                try Task.checkCancellation()
                let text: String = try autoreleasepool {
                    guard let page = document.page(at: index) else { throw ChatAttachmentError.invalidPDF }
                    return page.string ?? ""
                }
                byteCount += text.utf8.count + (index == 0 ? 0 : 2)
                guard byteCount <= Self.maximumFileByteCount else { throw ChatAttachmentError.extractedTextTooLarge }
                pages.append(text)
            }
            let text = pages.joined(separator: "\n\n")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ChatAttachmentError.noPDFText }
            return (text, count)
        }
    }

    // MARK: - 从会话引用安全加载

    /// 不接受任意文件 URL：目录必须与两个 UUID 完全匹配，且只读取 save 的固定文件名。
    func load(_ stored: StoredChatAttachment) throws -> ChatAttachment {
        try Task.checkCancellation()
        let directory = storageDirectory.appendingPathComponent(stored.conversationID.uuidString, isDirectory: true)
            .appendingPathComponent(stored.id.uuidString, isDirectory: true)
        let ext: String
        switch stored.type {
        case .image:
            ext = stored.fileURL.pathExtension
            guard ["jpg", "png"].contains(ext) else { throw ChatAttachmentError.unsafeStoragePath }
        case .pdf: ext = "pdf"
        case .text, .code:
            let candidate = (stored.fileName as NSString).pathExtension.lowercased()
            ext = ChatAttachmentType.textExtensions.contains(candidate) || ChatAttachmentType.codeExtensions.contains(candidate)
                ? candidate : "txt"
        }
        try validateStoredURL(stored.fileURL, expected: directory.appendingPathComponent("content.\(ext)"))
        if let thumbnail = stored.thumbnailURL {
            guard stored.type == .image else { throw ChatAttachmentError.unsafeStoragePath }
            try validateStoredURL(thumbnail, expected: directory.appendingPathComponent("thumbnail.png"))
        }
        guard try conversationDirectory(stored.conversationID, create: false) != nil,
              try ensureDirectory(directory, create: false) else { throw ChatAttachmentError.unreadableFile }
        let data = try readStoredFile(at: stored.fileURL)
        switch stored.type {
        case .image:
            // save 已压缩并归一方向；重新加载只验证/解码，不反复压缩 JPEG 造成多轮画质损失。
            let format: ChatAttachmentImageFormat = ext == "png" ? .png : .jpeg
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let identifier = CGImageSourceGetType(source),
                  identifier as String == (format == .png ? UTType.png.identifier : UTType.jpeg.identifier) else {
                throw ChatAttachmentError.invalidImage
            }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0, width <= Self.maximumImageDimension, height <= Self.maximumImageDimension else {
                throw ChatAttachmentError.invalidImage
            }
            let image = try downsample(source, index: index, maximumDimension: Self.maximumImageDimension)
            let thumbnail: Data
            if let thumbnailURL = stored.thumbnailURL {
                thumbnail = try readStoredFile(at: thumbnailURL)
            } else {
                let preview = try downsample(source, index: index, maximumDimension: Self.maximumThumbnailDimension)
                guard let encoded = NSBitmapImageRep(cgImage: preview).representation(using: .png, properties: [:]) else {
                    throw ChatAttachmentError.imageEncodingFailed
                }
                thumbnail = encoded
            }
            return .image(ChatImageAttachment(id: stored.id, fileName: stored.fileName, originalByteCount: data.count,
                data: data, format: format, pixelWidth: image.width, pixelHeight: image.height, thumbnailData: thumbnail))
        case .text, .code:
            return .file(ChatFileAttachment(id: stored.id, fileName: stored.fileName,
                kind: stored.type == .text ? .text : .code, data: data, text: try decodeText(data), pageCount: nil))
        case .pdf:
            let pdf = try extractPDF(data)
            return .file(ChatFileAttachment(id: stored.id, fileName: stored.fileName,
                kind: .pdf, data: data, text: pdf.text, pageCount: pdf.pageCount))
        }
    }

    private nonisolated func validateStoredURL(_ url: URL, expected: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              url.path == expected.path else { throw ChatAttachmentError.unsafeStoragePath }
    }

    /// 逐级 openat + O_NOFOLLOW，既拒绝断链/父级链接，也避免检查后换成链接的读取竞态。
    /// O_NONBLOCK 防止伪装成附件的 FIFO 在 fstat 前卡住 actor。
    private nonisolated func readStoredFile(at url: URL, limit: Int = maximumFileByteCount) throws -> Data {
        // The system-owned ancestors may legitimately be aliases (e.g. /var → /private/var).
        // Begin at the trusted support directory, then forbid links in every app-owned component.
        let base = applicationSupportDirectory.pathComponents
        let parent = url.deletingLastPathComponent().pathComponents
        guard parent.starts(with: base) else { throw ChatAttachmentError.unsafeStoragePath }
        var directoryFD = open(applicationSupportDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryFD >= 0 else { throw ChatAttachmentError.unreadableFile }
        defer { close(directoryFD) }
        for component in parent.dropFirst(base.count) {
            let next = openat(directoryFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else {
                throw errno == ELOOP || errno == ENOTDIR ? ChatAttachmentError.unsafeStoragePath : .unreadableFile
            }
            close(directoryFD)
            directoryFD = next
        }
        let descriptor = openat(directoryFD, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            throw errno == ELOOP ? ChatAttachmentError.unsafeStoragePath : .unreadableFile
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw ChatAttachmentError.unreadableFile }
        guard info.st_mode & S_IFMT == S_IFREG else { throw ChatAttachmentError.notRegularFile }
        guard info.st_size >= 0, info.st_size <= limit else { throw ChatAttachmentError.fileTooLarge }
        do {
            var data = Data()
            while true {
                try Task.checkCancellation()
                let remaining = limit + 1 - data.count
                guard let chunk = try handle.read(upToCount: min(65_536, remaining)), !chunk.isEmpty else { break }
                data.append(chunk)
                guard data.count <= limit else { throw ChatAttachmentError.fileTooLarge }
            }
            return data
        } catch let error as ChatAttachmentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ChatAttachmentError.unreadableFile
        }
    }

    // MARK: - 按会话保存与清理

    /// UI previews use only the small, generated PNG under the owning UUIDs, never an arbitrary URL from history.
    nonisolated func previewData(for reference: StoredChatAttachment) throws -> Data {
        guard reference.type == .image, let url = reference.thumbnailURL else { throw ChatAttachmentError.invalidImage }
        let expected = storageDirectory.appendingPathComponent(reference.conversationID.uuidString)
            .appendingPathComponent(reference.id.uuidString).appendingPathComponent("thumbnail.png")
        try validateStoredURL(url, expected: expected)
        return try readStoredFile(at: expected, limit: 512 * 1024)
    }

    /// 保存到 <Application Support>/<bundleID>/chat-attachments/<conversationID>/<attachmentID>/。
    /// 在同目录临时子目录中准备数据，再一次性重命名；失败不留下半个附件，也不覆盖已有附件。
    /// 图片保存压缩后的内容及 PNG 缩略图；文本 / PDF 保存原始字节，原文件不受影响。
    func save(_ attachment: ChatAttachment, conversationID: UUID) throws -> StoredChatAttachment {
        try Task.checkCancellation()
        guard attachment.data.count <= Self.maximumFileByteCount else { throw ChatAttachmentError.fileTooLarge }
        do {
            guard let conversation = try conversationDirectory(conversationID, create: true) else {
                throw ChatAttachmentError.storageFailed
            }
            let destination = conversation.appendingPathComponent(attachment.id.uuidString, isDirectory: true)
            if let attributes = try attributesIfPresent(destination) {
                guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                    throw ChatAttachmentError.unsafeStoragePath
                }
                throw ChatAttachmentError.attachmentAlreadyStored
            }
            let staging = conversation.appendingPathComponent(".\(UUID().uuidString).pending", isDirectory: true)
            try FileManager().createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager().removeItem(at: staging) }
            let contentName = "content.\(attachment.storageExtension)"
            try writePrivate(attachment.data, to: staging.appendingPathComponent(contentName))
            var thumbnailURL: URL?
            if case .image(let image) = attachment {
                try writePrivate(image.thumbnailData, to: staging.appendingPathComponent("thumbnail.png"))
                thumbnailURL = destination.appendingPathComponent("thumbnail.png")
            }
            try Task.checkCancellation()
            try FileManager().moveItem(at: staging, to: destination)
            return StoredChatAttachment(id: attachment.id, conversationID: conversationID, fileName: attachment.fileName,
                type: attachment.type, fileURL: destination.appendingPathComponent(contentName), thumbnailURL: thumbnailURL,
                byteCount: attachment.data.count)
        } catch let error as ChatAttachmentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ChatAttachmentError.storageFailed
        }
    }

    /// 幂等删除单个附件；删除最后一个附件时也移除空会话目录。
    func deleteAttachment(id: UUID, conversationID: UUID) throws {
        try mutateStorage {
            guard let conversation = try conversationDirectory(conversationID, create: false) else { return }
            let directory = conversation.appendingPathComponent(id.uuidString, isDirectory: true)
            if try ensureDirectory(directory, create: false) { try FileManager().removeItem(at: directory) }
            if try FileManager().contentsOfDirectory(atPath: conversation.path).isEmpty {
                try FileManager().removeItem(at: conversation)
            }
        }
    }

    /// 只清理指定会话，不触碰其他会话、源文件或同一 bundle 目录下的其他数据。
    func deleteAttachments(conversationID: UUID) throws {
        try removeConversationAttachments(conversationID: conversationID)
    }

    /// 供同步 SwiftData store 调用；只依赖不可变根路径，返回前完成清理，不创建后台删除任务。
    nonisolated func removeConversationAttachments(conversationID: UUID) throws {
        try mutateStorage {
            if let directory = try conversationDirectory(conversationID, create: false) {
                try FileManager().removeItem(at: directory)
            }
        }
    }

    /// 清理本模块的整个根目录；不会删除 bundle 的其他 Application Support 数据。
    func deleteAllAttachments() throws {
        try mutateStorage {
            if try prepareStorage(create: false) { try FileManager().removeItem(at: storageDirectory) }
        }
    }

    private nonisolated func conversationDirectory(_ id: UUID, create: Bool) throws -> URL? {
        guard try prepareStorage(create: create) else { return nil }
        let directory = storageDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        return try ensureDirectory(directory, create: create) ? directory : nil
    }

    private nonisolated func prepareStorage(create: Bool) throws -> Bool {
        // base 在初始化时解析系统路径中的符号链接；之后对本模块拥有的各级目录拒绝链接。
        guard try ensureDirectory(applicationSupportDirectory, create: create, intermediates: true),
              try ensureDirectory(storageDirectory.deletingLastPathComponent(), create: create),
              try ensureDirectory(storageDirectory, create: create) else { return false }
        return true
    }

    private nonisolated func ensureDirectory(_ url: URL, create: Bool, intermediates: Bool = false) throws -> Bool {
        // URL equality also compares the directory/trailing-slash hint. Compare paths
        // here so normal nonexistent directories are not mistaken for symbolic links.
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else {
            throw ChatAttachmentError.unsafeStoragePath
        }
        if let attributes = try attributesIfPresent(url) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw ChatAttachmentError.unsafeStoragePath
            }
            return true
        }
        guard create else { return false }
        try FileManager().createDirectory(at: url, withIntermediateDirectories: intermediates, attributes: [.posixPermissions: 0o700])
        return true
    }

    private nonisolated func attributesIfPresent(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            // attributesOfItem 不跟随末级符号链接，包括断开的链接。
            return try FileManager().attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager().setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private nonisolated func mutateStorage(_ operation: () throws -> Void) throws {
        try Task.checkCancellation()
        do {
            try operation()
        } catch let error as ChatAttachmentError {
            throw error
        } catch {
            throw ChatAttachmentError.storageFailed
        }
    }
}
