import AppKit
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
    private let applicationSupportDirectory: URL
    private let fileManager = FileManager()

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

    // MARK: - 按会话保存与清理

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
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fileManager.removeItem(at: staging) }
            let contentName = "content.\(attachment.storageExtension)"
            try writePrivate(attachment.data, to: staging.appendingPathComponent(contentName))
            var thumbnailURL: URL?
            if case .image(let image) = attachment {
                try writePrivate(image.thumbnailData, to: staging.appendingPathComponent("thumbnail.png"))
                thumbnailURL = destination.appendingPathComponent("thumbnail.png")
            }
            try Task.checkCancellation()
            try fileManager.moveItem(at: staging, to: destination)
            return StoredChatAttachment(id: attachment.id, conversationID: conversationID, fileName: attachment.fileName,
                type: attachment.type, fileURL: destination.appendingPathComponent(contentName), thumbnailURL: thumbnailURL)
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
            if try ensureDirectory(directory, create: false) { try fileManager.removeItem(at: directory) }
            if try fileManager.contentsOfDirectory(atPath: conversation.path).isEmpty {
                try fileManager.removeItem(at: conversation)
            }
        }
    }

    /// 只清理指定会话，不触碰其他会话、源文件或同一 bundle 目录下的其他数据。
    func deleteAttachments(conversationID: UUID) throws {
        try mutateStorage {
            if let directory = try conversationDirectory(conversationID, create: false) {
                try fileManager.removeItem(at: directory)
            }
        }
    }

    /// 清理本模块的整个根目录；不会删除 bundle 的其他 Application Support 数据。
    func deleteAllAttachments() throws {
        try mutateStorage {
            if try prepareStorage(create: false) { try fileManager.removeItem(at: storageDirectory) }
        }
    }

    private func conversationDirectory(_ id: UUID, create: Bool) throws -> URL? {
        guard try prepareStorage(create: create) else { return nil }
        let directory = storageDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        return try ensureDirectory(directory, create: create) ? directory : nil
    }

    private func prepareStorage(create: Bool) throws -> Bool {
        // base 在初始化时解析系统路径中的符号链接；之后对本模块拥有的各级目录拒绝链接。
        guard try ensureDirectory(applicationSupportDirectory, create: create, intermediates: true),
              try ensureDirectory(storageDirectory.deletingLastPathComponent(), create: create),
              try ensureDirectory(storageDirectory, create: create) else { return false }
        return true
    }

    private func ensureDirectory(_ url: URL, create: Bool, intermediates: Bool = false) throws -> Bool {
        if let attributes = try attributesIfPresent(url) {
            guard attributes[.type] as? FileAttributeType == .typeDirectory else {
                throw ChatAttachmentError.unsafeStoragePath
            }
            return true
        }
        guard create else { return false }
        try fileManager.createDirectory(at: url, withIntermediateDirectories: intermediates, attributes: [.posixPermissions: 0o700])
        return true
    }

    private func attributesIfPresent(_ url: URL) throws -> [FileAttributeKey: Any]? {
        do {
            // attributesOfItem 不跟随末级符号链接，包括断开的链接。
            return try fileManager.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func writePrivate(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func mutateStorage(_ operation: () throws -> Void) throws {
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
