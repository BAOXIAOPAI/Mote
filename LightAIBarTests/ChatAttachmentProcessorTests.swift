import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import LightAIBar

/// 图片、PDF 和磁盘数据均在测试中生成；串行执行以限制大图 / 边界文件的峰值内存。
@Suite(.serialized)
struct ChatAttachmentProcessorTests {
    @Test(arguments: ["photo.JPG", "image.png", "animation.gif", "photo.heic", "photo.heif", "scan.TIFF", "image.bmp", "image.webp"])
    func recognizesImageTypes(_ name: String) {
        #expect(ChatAttachmentType.detect(fileName: name) == .image)
    }

    @Test(arguments: ["notes.TXT", "readme.md", "table.csv", "table.tsv", "app.log", "README", "LICENSE"])
    func recognizesTextTypes(_ name: String) {
        #expect(ChatAttachmentType.detect(fileName: name) == .text)
    }

    @Test(arguments: ["App.SWIFT", "main.py", "app.tsx", "script.sh", "data.json", "config.yml", "Makefile", "Dockerfile", ".env", ".gitignore"])
    func recognizesCodeTypes(_ name: String) {
        #expect(ChatAttachmentType.detect(fileName: name) == .code)
    }

    @Test(arguments: ["archive.zip", "document.docx", "program.exe", "unknown", "image.png.exe"])
    func rejectsUnsupportedTypes(_ name: String) {
        #expect(ChatAttachmentType.detect(fileName: name) == nil)
        #expect(ChatAttachmentType.detect(fileName: "report.PDF") == .pdf)
    }

    @Test func largeImageResizesAndProducesMatchingDataURLAndThumbnail() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let source = try makeAttachmentImage(width: 4_096, height: 2_048)
        let url = try workspace.file(source, named: "large.png")
        guard case .image(let image) = try await processor.processFile(at: url) else {
            Issue.record("应识别为图片附件")
            return
        }
        #expect(image.pixelWidth == 2_048)
        #expect(image.pixelHeight == 1_024)
        #expect(image.originalByteCount == source.count)
        #expect(image.byteCount == image.data.count)
        let bitmap = try #require(NSBitmapImageRep(data: image.data))
        #expect(bitmap.pixelsWide == image.pixelWidth)
        #expect(bitmap.pixelsHigh == image.pixelHeight)
        let thumbnail = try #require(NSBitmapImageRep(data: image.thumbnailData))
        #expect(thumbnail.pixelsWide == 256)
        #expect(thumbnail.pixelsHigh == 128)
        let prefix = "data:\(image.mimeType);base64,"
        #expect(image.dataURL.hasPrefix(prefix))
        #expect(Data(base64Encoded: String(image.dataURL.dropFirst(prefix.count))) == image.data)
        #expect(!FileManager.default.fileExists(atPath: processor.storageDirectory.path))
        #expect(try Data(contentsOf: url) == source)
    }

    @Test(arguments: [false, true])
    func smallImagesAreNotUpscaledAndTransparencyIsPreserved(_ alpha: Bool) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let image = try await workspace.processor().processImage(
            data: makeAttachmentImage(width: 80, height: 40, alpha: alpha), fileName: "small.png")
        #expect(image.pixelWidth == 80)
        #expect(image.pixelHeight == 40)
        let thumbnail = try #require(NSBitmapImageRep(data: image.thumbnailData))
        #expect(thumbnail.pixelsWide == 80)
        #expect(thumbnail.pixelsHigh == 40)
        if alpha {
            #expect(image.format == .png)
            #expect(image.mimeType == "image/png")
            #expect(image.dataURL.hasPrefix("data:image/png;base64,"))
            let bitmap = try #require(NSBitmapImageRep(data: image.data))
            #expect(bitmap.hasAlpha)
            let color = try #require(bitmap.colorAt(x: 10, y: 10))
            #expect(color.alphaComponent < 0.6)
            #expect(thumbnail.hasAlpha)
        }
    }

    @Test func opaquePhotographicContentUsesSmallerJPEG() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let source = try makeAttachmentImage(width: 640, height: 480, noisy: true)
        let image = try await workspace.processor().processImage(data: source, fileName: "noise.png")
        #expect(image.format == .jpeg)
        #expect(image.mimeType == "image/jpeg")
        #expect(image.data.count < source.count)
        #expect(image.dataURL.hasPrefix("data:image/jpeg;base64,"))
        #expect(image.data.starts(with: [0xFF, 0xD8]))
    }

    @Test func portraitImageResizesWithCorrectAspectRatio() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let image = try await workspace.processor().processImage(data: makeAttachmentImage(width: 900, height: 3_600))
        #expect(image.pixelWidth == 512)
        #expect(image.pixelHeight == 2_048)
    }

    @Test func exifOrientationIsAppliedBeforeEncoding() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let original = try makeAttachmentImage(width: 800, height: 400)
        let source = try #require(CGImageSourceCreateWithData(original as CFData, nil))
        let cgImage = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let oriented = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(oriented, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let image = try await workspace.processor().processImage(data: oriented as Data, fileName: "rotated.jpg")
        #expect(image.pixelWidth == 400)
        #expect(image.pixelHeight == 800)
        let thumbnail = try #require(NSBitmapImageRep(data: image.thumbnailData))
        #expect(thumbnail.pixelsWide == 128)
        #expect(thumbnail.pixelsHigh == 256)
    }

    @Test(arguments: [Data(), Data("not an image".utf8), Data("%PDF-1.4\n".utf8)])
    func rejectsInvalidImageData(_ data: Data) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        await #expect(throws: ChatAttachmentError.invalidImage) { try await processor.processImage(data: data) }
    }

    @Test(arguments: ["notes.md", "Main.SWIFT", "data.csv", "README", "Dockerfile"])
    func readsUTF8TextAndCodeWithoutChangingWhitespace(_ name: String) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let expected = "你好，附件 👋\r\n\tlet answer = 42\n\n"
        let bytes = Data(("\u{FEFF}" + expected).utf8)
        guard case .file(let file) = try await workspace.processor().processFile(at: workspace.file(bytes, named: name)) else {
            Issue.record("应识别为文件附件")
            return
        }
        #expect(file.text == expected)
        #expect(file.data == bytes)
        #expect(file.byteCount == bytes.count)
        #expect(file.pageCount == nil)
        #expect(file.kind == (ChatAttachmentType.detect(fileName: name) == .text ? .text : .code))
        #expect(file.mimeType == "text/plain")
    }

    @Test func acceptsEmptyTextAndExactlyTwentyMiB() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        guard case .file(let empty) = try await processor.processFile(at: workspace.file(Data(), named: "empty.txt")) else {
            Issue.record("空文本应可读取")
            return
        }
        #expect(empty.text.isEmpty)
        let data = Data(repeating: 0x61, count: ChatAttachmentProcessor.maximumFileByteCount)
        guard case .file(let boundary) = try await processor.processFile(at: workspace.file(data, named: "boundary.txt")) else {
            Issue.record("恰好 20 MiB 的文本应可读取")
            return
        }
        #expect(boundary.byteCount == data.count)
        #expect(boundary.text.utf8.count == data.count)
    }

    @Test(arguments: [Data([0x61, 0, 0x62]), Data([0x1B, 0x5B, 0x6D]), Data("%PDF-1.4".utf8), Data("bplist00".utf8), Data("hello\u{0085}world".utf8)])
    func rejectsBinaryContentDisguisedAsText(_ data: Data) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let url = try workspace.file(data, named: "fake.swift")
        await #expect(throws: ChatAttachmentError.binaryFile) { try await processor.processFile(at: url) }
    }

    @Test func rejectsInvalidUTF8RatherThanReplacingBytes() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let url = try workspace.file(Data([0xC3, 0x28]), named: "invalid.txt")
        await #expect(throws: ChatAttachmentError.invalidUTF8) { try await processor.processFile(at: url) }
    }

    @Test(arguments: ["huge.txt", "huge.pdf", "huge.png"])
    func rejectsOversizedFilesBeforeParsing(_ name: String) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let url = try workspace.file(Data(), named: name)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(ChatAttachmentProcessor.maximumFileByteCount + 1))
        try handle.close()
        let processor = try workspace.processor()
        await #expect(throws: ChatAttachmentError.fileTooLarge) { try await processor.processFile(at: url) }
    }

    @Test func rejectsOversizedInMemoryImages() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let data = Data(repeating: 0, count: ChatAttachmentProcessor.maximumFileByteCount + 1)
        await #expect(throws: ChatAttachmentError.fileTooLarge) { try await processor.processImage(data: data) }
    }

    @Test func rejectsRemoteURLsDirectoriesMissingAndUnsupportedFiles() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let remote = try #require(URL(string: "https://example.invalid/notes.txt"))
        await #expect(throws: ChatAttachmentError.invalidFileURL) { try await processor.processFile(at: remote) }
        let directory = workspace.url.appendingPathComponent("folder.txt")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        await #expect(throws: ChatAttachmentError.notRegularFile) { try await processor.processFile(at: directory) }
        let missing = workspace.url.appendingPathComponent("missing.txt")
        await #expect(throws: ChatAttachmentError.unreadableFile) { try await processor.processFile(at: missing) }
        let zip = try workspace.file(Data([0x50, 0x4B, 3, 4]), named: "archive.zip")
        await #expect(throws: ChatAttachmentError.unsupportedFileType) { try await processor.processFile(at: zip) }
    }

    @Test func extractsEveryPDFPageInOrderAndRetainsOriginalBytes() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let data = try makeAttachmentPDF(pages: ["First page", "", "Last page"])
        guard case .file(let file) = try await workspace.processor().processFile(at: workspace.file(data, named: "report.PDF")) else {
            Issue.record("应识别为 PDF 文件附件")
            return
        }
        #expect(file.kind == .pdf)
        #expect(file.mimeType == "application/pdf")
        #expect(file.pageCount == 3)
        let first = try #require(file.text.range(of: "First page"))
        let last = try #require(file.text.range(of: "Last page"))
        #expect(first.lowerBound < last.lowerBound)
        #expect(file.text.contains("\n\n\n\n"))
        #expect(file.data == data)
    }

    @Test func rejectsDamagedAndTextlessPDFs() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let invalid = try workspace.file(Data("not a PDF".utf8), named: "invalid.pdf")
        await #expect(throws: ChatAttachmentError.invalidPDF) { try await processor.processFile(at: invalid) }
        let blank = try workspace.file(makeAttachmentPDF(pages: ["", ""]), named: "scan.pdf")
        await #expect(throws: ChatAttachmentError.noPDFText) { try await processor.processFile(at: blank) }
    }

    @Test func rejectsPasswordProtectedPDFs() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let data = try makeAttachmentPDF(pages: ["Private text"], options: [
            kCGPDFContextOwnerPassword: "owner-password", kCGPDFContextUserPassword: "reader-password",
        ])
        let document = try #require(PDFDocument(data: data))
        #expect(document.isLocked)
        let processor = try workspace.processor()
        let url = try workspace.file(data, named: "locked.pdf")
        await #expect(throws: ChatAttachmentError.lockedPDF) { try await processor.processFile(at: url) }
    }

    @Test func respectsPDFCopyingRestrictionsEvenWhenUnlocked() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let data = try makeAttachmentPDF(pages: ["Restricted text"], options: [
            kCGPDFContextOwnerPassword: "owner-password", kCGPDFContextUserPassword: "",
            kCGPDFContextAllowsCopying: false,
        ])
        let document = try #require(PDFDocument(data: data))
        #expect(!document.isLocked)
        #expect(!document.allowsCopying)
        let processor = try workspace.processor()
        let url = try workspace.file(data, named: "restricted.pdf")
        await #expect(throws: ChatAttachmentError.pdfCopyingNotAllowed) { try await processor.processFile(at: url) }
    }

    @Test func savesImagesTextAndPDFsInIsolatedConversationDirectories() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let conversationID = UUID()
        let image = ChatAttachment.image(try await processor.processImage(
            data: makeAttachmentImage(width: 120, height: 60, alpha: true), fileName: "../../escape.png"))
        let textURL = try workspace.file(Data("保留原文\r\n".utf8), named: "notes.txt")
        let text = try await processor.processFile(at: textURL)
        let pdf = try await processor.processFile(at: workspace.file(makeAttachmentPDF(pages: ["Persisted PDF"]), named: "report.pdf"))
        for attachment in [image, text, pdf] {
            let stored = try await processor.save(attachment, conversationID: conversationID)
            let directory = processor.storageDirectory.appendingPathComponent(conversationID.uuidString)
                .appendingPathComponent(attachment.id.uuidString)
            #expect(stored.fileURL.deletingLastPathComponent() == directory)
            #expect(stored.id == attachment.id)
            #expect(stored.conversationID == conversationID)
            #expect(stored.fileName == attachment.fileName)
            #expect(stored.type == attachment.type)
            #expect(try Data(contentsOf: stored.fileURL) == attachment.data)
            let permissions = try FileManager.default.attributesOfItem(atPath: stored.fileURL.path)[.posixPermissions] as? Int
            #expect(permissions == 0o600)
            if case .image(let content) = attachment {
                let thumbnail = try #require(stored.thumbnailURL)
                #expect(try Data(contentsOf: thumbnail) == content.thumbnailData)
            } else {
                #expect(stored.thumbnailURL == nil)
            }
            let decoded = try JSONDecoder().decode(ChatAttachment.self, from: JSONEncoder().encode(attachment))
            #expect(decoded == attachment)
            #expect(try JSONDecoder().decode(StoredChatAttachment.self, from: JSONEncoder().encode(stored)) == stored)
        }
        #expect(try Data(contentsOf: textURL) == text.data)
        #expect(!FileManager.default.fileExists(atPath: workspace.url.appendingPathComponent("escape.png").path))
    }

    @Test func duplicateSaveDoesNotOverwriteOrLeaveStagingDirectories() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let attachment = try await processor.processFile(at: workspace.file(Data("original".utf8), named: "file.txt"))
        let conversationID = UUID()
        let stored = try await processor.save(attachment, conversationID: conversationID)
        await #expect(throws: ChatAttachmentError.attachmentAlreadyStored) { try await processor.save(attachment, conversationID: conversationID) }
        #expect(try Data(contentsOf: stored.fileURL) == attachment.data)
        let children = try FileManager.default.contentsOfDirectory(atPath: stored.fileURL.deletingLastPathComponent().deletingLastPathComponent().path)
        #expect(children == [attachment.id.uuidString])
    }

    @Test func deletingImageRemovesThumbnailButKeepsSiblingAttachment() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let conversationID = UUID()
        let image = ChatAttachment.image(try await processor.processImage(data: makeAttachmentImage(width: 64, height: 32)))
        let text = try await processor.processFile(at: workspace.file(Data("keep".utf8), named: "keep.txt"))
        let storedImage = try await processor.save(image, conversationID: conversationID)
        let storedText = try await processor.save(text, conversationID: conversationID)
        let thumbnailURL = try #require(storedImage.thumbnailURL)
        try await processor.deleteAttachment(id: image.id, conversationID: conversationID)
        #expect(!FileManager.default.fileExists(atPath: storedImage.fileURL.path))
        #expect(!FileManager.default.fileExists(atPath: thumbnailURL.path))
        #expect(try Data(contentsOf: storedText.fileURL) == text.data)
        try await processor.deleteAttachment(id: text.id, conversationID: conversationID)
        #expect(!FileManager.default.fileExists(atPath: storedText.fileURL.deletingLastPathComponent().deletingLastPathComponent().path))
    }

    @Test func deletionIsIdempotentAndNeverTouchesOtherData() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let source = try workspace.file(Data("source".utf8), named: "source.txt")
        let attachment = try await processor.processFile(at: source)
        let first = UUID(), second = UUID()
        let storedFirst = try await processor.save(attachment, conversationID: first)
        let storedSecond = try await processor.save(attachment, conversationID: second)
        let unrelated = processor.storageDirectory.deletingLastPathComponent().appendingPathComponent("default.store")
        try Data("unrelated".utf8).write(to: unrelated)
        try await processor.deleteAttachment(id: attachment.id, conversationID: first)
        try await processor.deleteAttachment(id: attachment.id, conversationID: first)
        #expect(!FileManager.default.fileExists(atPath: storedFirst.fileURL.deletingLastPathComponent().deletingLastPathComponent().path))
        #expect(FileManager.default.fileExists(atPath: storedSecond.fileURL.path))
        _ = try await processor.save(attachment, conversationID: first)
        try await processor.deleteAttachments(conversationID: first)
        try await processor.deleteAttachments(conversationID: first)
        #expect(FileManager.default.fileExists(atPath: storedSecond.fileURL.path))
        try await processor.deleteAllAttachments()
        try await processor.deleteAllAttachments()
        #expect(!FileManager.default.fileExists(atPath: processor.storageDirectory.path))
        #expect(try Data(contentsOf: unrelated) == Data("unrelated".utf8))
        #expect(try Data(contentsOf: source) == attachment.data)
    }

    @Test(arguments: ["bundle", "root", "conversation"])
    func rejectsSymlinkedStorageDirectories(_ component: String) async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let conversationID = UUID()
        let outside = workspace.url.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
        let marker = outside.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: marker)
        let target: URL
        switch component {
        case "bundle": target = processor.storageDirectory.deletingLastPathComponent()
        case "root": target = processor.storageDirectory
        default: target = processor.storageDirectory.appendingPathComponent(conversationID.uuidString)
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: outside)
        let attachment = try await processor.processFile(at: workspace.file(Data("text".utf8), named: "text.txt"))
        await #expect(throws: ChatAttachmentError.unsafeStoragePath) { try await processor.save(attachment, conversationID: conversationID) }
        await #expect(throws: ChatAttachmentError.unsafeStoragePath) { try await processor.deleteAttachments(conversationID: conversationID) }
        #expect(try Data(contentsOf: marker) == Data("keep".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep.txt"])
    }

    @Test func invalidStorageIdentifiersAndRemoteRootsAreRejected() throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        for identifier in ["", ".", "..", "../other", "com/example", "com\\example", "bad\u{0}id"] {
            #expect(throws: ChatAttachmentError.unsafeStoragePath) { try workspace.processor(bundleIdentifier: identifier) }
        }
        let remote = try #require(URL(string: "https://example.invalid/"))
        #expect(throws: ChatAttachmentError.invalidFileURL) { try ChatAttachmentProcessor(applicationSupportDirectory: remote) }
        let processor = try ChatAttachmentProcessor()
        #expect(processor.storageDirectory.lastPathComponent == "chat-attachments")
        #expect(processor.storageDirectory.deletingLastPathComponent().lastPathComponent == (Bundle.main.bundleIdentifier ?? "com.baoxiaopai.LightAIBar"))
    }

    @Test func concurrentCallersCanProcessAndSaveWithoutSharedMutableModels() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let url = try workspace.file(Data("concurrent".utf8), named: "file.txt")
        let conversationID = UUID()
        let stored = try await withThrowingTaskGroup(of: StoredChatAttachment.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let attachment = try await processor.processFile(at: url)
                    return try await processor.save(attachment, conversationID: conversationID)
                }
            }
            var results: [StoredChatAttachment] = []
            for try await result in group { results.append(result) }
            return results
        }
        #expect(stored.count == 8)
        #expect(Set(stored.map(\.id)).count == 8)
        #expect(Set(stored.map(\.fileURL)).count == 8)
        for item in stored { #expect(try Data(contentsOf: item.fileURL) == Data("concurrent".utf8)) }
        try await processor.deleteAttachments(conversationID: conversationID)
    }

    @Test func cancellationIsPreservedWithoutWritingFiles() async throws {
        let workspace = try AttachmentTestWorkspace()
        defer { workspace.remove() }
        let processor = try workspace.processor()
        let attachment = try await processor.processFile(at: workspace.file(Data("text".utf8), named: "file.txt"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await processor.save(attachment, conversationID: UUID())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: processor.storageDirectory.path))
    }

    @Test func everyErrorHasIndependentChineseAndEnglishDescriptions() {
        let errors: [ChatAttachmentError] = [
            .unsupportedFileType, .invalidFileURL, .notRegularFile, .unreadableFile, .fileTooLarge,
            .binaryFile, .invalidUTF8, .invalidImage, .imageEncodingFailed, .invalidPDF, .lockedPDF,
            .pdfCopyingNotAllowed, .noPDFText, .extractedTextTooLarge, .unsafeStoragePath,
            .attachmentAlreadyStored, .storageFailed,
        ]
        for error in errors {
            let english = error.localizedDescription(languageCode: "en")
            let chinese = error.localizedDescription(languageCode: "zh-Hans")
            #expect(!english.isEmpty)
            #expect(!chinese.isEmpty)
            #expect(english != chinese)
            #expect(error.localizedDescription(languageCode: "zh-Hant") == chinese)
            #expect(error.localizedDescription(languageCode: "fr") == english)
            #expect(error.errorDescription != nil)
        }
    }
}

private struct AttachmentTestWorkspace {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("LightAIBar-AttachmentTests-\(UUID().uuidString)", isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func processor(bundleIdentifier: String = "test.LightAIBar.Attachments") throws -> ChatAttachmentProcessor {
        try ChatAttachmentProcessor(applicationSupportDirectory: url.appendingPathComponent("Application Support", isDirectory: true),
            bundleIdentifier: bundleIdentifier)
    }

    func file(_ data: Data, named name: String) throws -> URL {
        let file = url.appendingPathComponent(name)
        try data.write(to: file)
        return file
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
}

private func makeAttachmentImage(width: Int, height: Int, alpha: Bool = false, noisy: Bool = false) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue))
    if noisy {
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var state: UInt32 = 42
        for index in 0..<(width * height) {
            state = state &* 1_664_525 &+ 1_013_904_223
            pixels[index * 4] = UInt8(truncatingIfNeeded: state >> 24)
            pixels[index * 4 + 1] = UInt8(truncatingIfNeeded: state >> 16)
            pixels[index * 4 + 2] = UInt8(truncatingIfNeeded: state >> 8)
            pixels[index * 4 + 3] = 255
        }
    } else {
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: alpha ? 0.4 : 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    let image = try #require(context.makeImage())
    return try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
}

private func makeAttachmentPDF(pages: [String], options: [CFString: Any] = [:]) throws -> Data {
    let data = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: data))
    var bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    let context = try #require(CGContext(consumer: consumer, mediaBox: &bounds, options as CFDictionary))
    for text in pages {
        context.beginPDFPage(nil)
        if !text.isEmpty {
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 14, nil),
            ])
            context.textPosition = CGPoint(x: 30, y: 220)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}
