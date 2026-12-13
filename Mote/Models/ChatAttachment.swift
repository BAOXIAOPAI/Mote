import Foundation

/// 附件类型只由明确的白名单判定；文件内容仍须经过处理器验证，不能信任扩展名。
enum ChatAttachmentType: String, Codable, CaseIterable, Sendable {
    case image, text, code, pdf

    static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "heic", "heif", "tif", "tiff", "bmp", "webp",
    ]
    static let textExtensions: Set<String> = [
        "txt", "text", "md", "markdown", "rst", "csv", "tsv", "log",
    ]
    static let codeExtensions: Set<String> = [
        "swift", "c", "h", "m", "mm", "cc", "cpp", "cxx", "hpp", "hxx",
        "py", "pyw", "js", "jsx", "mjs", "cjs", "ts", "tsx", "java", "kt", "kts",
        "go", "rs", "rb", "php", "cs", "fs", "fsx", "vb", "sh", "bash", "zsh", "fish",
        "sql", "r", "lua", "pl", "pm", "scala", "sc", "dart", "ex", "exs", "erl", "hrl",
        "clj", "cljs", "cljc", "edn", "hs", "ml", "mli", "vue", "svelte", "astro",
        "html", "htm", "css", "scss", "sass", "less", "json", "jsonl", "ndjson", "ipynb",
        "yaml", "yml", "toml", "xml", "svg", "ini", "cfg", "conf", "properties", "env",
        "tex", "bib", "cmake", "gradle", "graphql", "proto", "diff", "patch",
    ]
    private static let codeFileNames: Set<String> = [
        "makefile", "dockerfile", "gemfile", "podfile", "brewfile", "rakefile",
        ".gitignore", ".gitattributes", ".dockerignore", ".editorconfig", ".env", ".bashrc", ".zshrc",
    ]
    private static let textFileNames: Set<String> = ["readme", "license", "licence", "changelog"]

    static func detect(fileName: String) -> Self? {
        let name = (fileName as NSString).lastPathComponent.lowercased()
        let ext = (name as NSString).pathExtension
        if imageExtensions.contains(ext) { return .image }
        if textExtensions.contains(ext) || textFileNames.contains(name) { return .text }
        if codeExtensions.contains(ext) || codeFileNames.contains(name) { return .code }
        return ext == "pdf" ? .pdf : nil
    }
}

enum ChatAttachmentImageFormat: String, Codable, Sendable {
    case jpeg, png

    var mimeType: String { self == .jpeg ? "image/jpeg" : "image/png" }
    var filenameExtension: String { self == .jpeg ? "jpg" : "png" }
}

/// 只传递压缩后的字节和像素尺寸，不让 NSImage / NSBitmapImageRep 跨 actor 边界。
/// 缩略图为 PNG，长边最多 256 像素；dataURL 按需生成，避免在模型中重复保留 base64。
struct ChatImageAttachment: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let fileName: String
    let originalByteCount: Int
    let data: Data
    let format: ChatAttachmentImageFormat
    let pixelWidth: Int
    let pixelHeight: Int
    let thumbnailData: Data

    var byteCount: Int { data.count }
    var mimeType: String { format.mimeType }
    var dataURL: String { "data:\(mimeType);base64,\(data.base64EncodedString())" }
}

/// 保留原始文件字节以便落盘；text 是 UTF-8 解码结果或 PDF 的逐页文本。
/// PDF 不执行 OCR：没有可提取文本时返回明确错误，而不是发送空内容。
struct ChatFileAttachment: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case text, code, pdf
    }

    let id: UUID
    let fileName: String
    let kind: Kind
    let data: Data
    let text: String
    let pageCount: Int?

    var byteCount: Int { data.count }
    var mimeType: String { kind == .pdf ? "application/pdf" : "text/plain" }

    /// 绝不把原始文件名直接拼进存储路径。无扩展名源码统一按纯文本保存。
    var storageExtension: String {
        if kind == .pdf { return "pdf" }
        let ext = (fileName as NSString).pathExtension.lowercased()
        return ChatAttachmentType.textExtensions.contains(ext) || ChatAttachmentType.codeExtensions.contains(ext)
            ? ext : "txt"
    }
}

enum ChatAttachment: Codable, Equatable, Sendable, Identifiable {
    case image(ChatImageAttachment)
    case file(ChatFileAttachment)

    var id: UUID {
        switch self {
        case .image(let image): image.id
        case .file(let file): file.id
        }
    }

    var fileName: String {
        switch self {
        case .image(let image): image.fileName
        case .file(let file): file.fileName
        }
    }

    var type: ChatAttachmentType {
        switch self {
        case .image: .image
        case .file(let file):
            switch file.kind {
            case .text: .text
            case .code: .code
            case .pdf: .pdf
            }
        }
    }

    var data: Data {
        switch self {
        case .image(let image): image.data
        case .file(let file): file.data
        }
    }

    var mimeType: String {
        switch self {
        case .image(let image): image.mimeType
        case .file(let file): file.mimeType
        }
    }

    var storageExtension: String {
        switch self {
        case .image(let image): image.format.filenameExtension
        case .file(let file): file.storageExtension
        }
    }
}

/// save 返回的本地文件位置。删除只接受 UUID，不信任调用方提供的任意 URL。
struct StoredChatAttachment: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let conversationID: UUID
    let fileName: String
    let type: ChatAttachmentType
    let fileURL: URL
    let thumbnailURL: URL?
    /// 仅保存大小和本地引用，不把原文件或图片 base64 写进会话 JSON。
    let byteCount: Int?

    init(id: UUID, conversationID: UUID, fileName: String, type: ChatAttachmentType,
         fileURL: URL, thumbnailURL: URL?, byteCount: Int? = nil) {
        self.id = id
        self.conversationID = conversationID
        self.fileName = fileName
        self.type = type
        self.fileURL = fileURL
        self.thumbnailURL = thumbnailURL
        self.byteCount = byteCount
    }
}

/// 模块自包含的中英文错误，不依赖宿主的 Localizable.xcstrings。
enum ChatAttachmentError: LocalizedError, Equatable, Sendable {
    case unsupportedFileType
    case invalidFileURL
    case notRegularFile
    case unreadableFile
    case fileTooLarge
    case binaryFile
    case invalidUTF8
    case invalidImage
    case imageEncodingFailed
    case invalidPDF
    case lockedPDF
    case pdfCopyingNotAllowed
    case noPDFText
    case extractedTextTooLarge
    case unsafeStoragePath
    case attachmentAlreadyStored
    case storageFailed

    var errorDescription: String? {
        localizedDescription(languageCode: Locale.preferredLanguages.first ?? "en")
    }

    /// 同样可由未来的 UI 显式指定语言；任意中文变体使用简体中文，其余语言回退英文。
    func localizedDescription(languageCode: String) -> String {
        let chinese = languageCode.lowercased().hasPrefix("zh")
        switch self {
        case .unsupportedFileType:
            return chinese ? "不支持此附件类型。请选择图片、UTF-8 文本、代码或 PDF 文件。"
                : "Unsupported attachment type. Choose an image, UTF-8 text, code, or PDF file."
        case .invalidFileURL:
            return chinese ? "附件必须是本地文件。" : "Attachments must be local files."
        case .notRegularFile:
            return chinese ? "请选择普通文件，而不是文件夹或特殊文件。" : "Choose a regular file, not a folder or special file."
        case .unreadableFile:
            return chinese ? "无法读取附件。请检查文件是否存在及读取权限。" : "Cannot read the attachment. Check that it exists and is readable."
        case .fileTooLarge:
            return chinese ? "附件不能超过 20 MB（20 × 1024 × 1024 字节）。" : "Attachments must not exceed 20 MB (20 × 1024 × 1024 bytes)."
        case .binaryFile:
            return chinese ? "此文件包含二进制内容，不能作为文本或代码读取。" : "This file contains binary content and cannot be read as text or code."
        case .invalidUTF8:
            return chinese ? "文本或代码文件必须使用有效的 UTF-8 编码。" : "Text and code files must use valid UTF-8 encoding."
        case .invalidImage:
            return chinese ? "无法解码图片，文件可能已损坏或格式不受支持。" : "Cannot decode the image. It may be damaged or use an unsupported format."
        case .imageEncodingFailed:
            return chinese ? "无法压缩图片或生成缩略图。" : "Cannot compress the image or generate its thumbnail."
        case .invalidPDF:
            return chinese ? "无法读取 PDF，文件可能已损坏。" : "Cannot read the PDF. It may be damaged."
        case .lockedPDF:
            return chinese ? "PDF 受密码保护，请先解锁文件。" : "The PDF is password-protected. Unlock it first."
        case .pdfCopyingNotAllowed:
            return chinese ? "此 PDF 的权限不允许提取文本。" : "This PDF does not allow text extraction."
        case .noPDFText:
            return chinese ? "PDF 中没有可提取的文本；此模块不执行 OCR。" : "The PDF contains no extractable text; this module does not perform OCR."
        case .extractedTextTooLarge:
            return chinese ? "PDF 提取的文本超过 20 MB，无法处理。" : "The extracted PDF text exceeds 20 MB and cannot be processed."
        case .unsafeStoragePath:
            return chinese ? "附件存储路径无效，或包含不安全的符号链接。" : "The attachment storage path is invalid or contains an unsafe symbolic link."
        case .attachmentAlreadyStored:
            return chinese ? "此附件已保存到该会话，不会覆盖已有文件。" : "This attachment is already saved in this conversation; existing files will not be overwritten."
        case .storageFailed:
            return chinese ? "无法保存或清理附件，请检查存储空间和文件权限。" : "Cannot save or clean up attachments. Check disk space and file permissions."
        }
    }
}
