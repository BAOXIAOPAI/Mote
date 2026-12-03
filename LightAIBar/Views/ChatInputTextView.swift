import AppKit

/// Keep ordinary text/IME handling native, intercepting only image and file input.
final class ChatInputTextView: NSTextView {
    var onAttachmentPaste: ((NSPasteboard) -> Bool)?

    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .png, .tiff, .init("public.jpeg"), .init("public.heic"),
    ]

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if onAttachmentPaste?(NSPasteboard.general) == true { return }
        super.paste(sender)
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), isEditable,
           NSPasteboard.general.availableType(from: Self.attachmentTypes) != nil { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard isEditable else { return false }
        if onAttachmentPaste?(pboard) == true { return true }
        return super.readSelection(from: pboard, type: type)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if acceptsAttachments(sender) { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if acceptsAttachments(sender) { return .copy }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        if onAttachmentPaste?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }

    private func acceptsAttachments(_ sender: any NSDraggingInfo) -> Bool {
        isEditable && sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil
    }
}

/// A bounded horizontal strip: six images never widen the panel or grow it vertically.
final class ChatAttachmentStrip: NSScrollView {
    private let items = NSStackView()
    private var shown: [StoredChatAttachment] = []
    private var enabled = true
    var onRemove: ((UUID) -> Void)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        items.orientation = .horizontal
        items.alignment = .centerY
        items.spacing = 6
        items.translatesAutoresizingMaskIntoConstraints = false
        documentView = items
        items.heightAnchor.constraint(equalTo: contentView.heightAnchor).isActive = true
        heightAnchor.constraint(equalToConstant: 64).isActive = true
        isHidden = true
        setAccessibilityLabel(String(localized: "Attachments"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func update(_ attachments: [StoredChatAttachment], enabled: Bool, processor: ChatAttachmentProcessor?) {
        guard attachments != shown || self.enabled != enabled else { return }
        shown = attachments
        self.enabled = enabled
        for item in items.arrangedSubviews {
            items.removeArrangedSubview(item)
            item.removeFromSuperview()
        }
        for attachment in attachments {
            let symbol = attachment.type == .image ? "photo" : "doc.text"
            let image = (try? processor?.previewData(for: attachment)).flatMap(NSImage.init(data:))
                ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSImage()
            let preview = NSImageView(image: image)
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                preview.widthAnchor.constraint(equalToConstant: attachment.type == .image ? 48 : 20),
                preview.heightAnchor.constraint(equalToConstant: 44),
            ])
            preview.setAccessibilityLabel(attachment.fileName)
            let name = NSTextField(labelWithString: attachment.fileName)
            name.font = .systemFont(ofSize: 11)
            name.lineBreakMode = .byTruncatingMiddle
            name.maximumNumberOfLines = 1
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 100).isActive = true
            let size = NSTextField(labelWithString: attachment.byteCount.map {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
            } ?? "")
            size.font = .systemFont(ofSize: 10)
            size.textColor = .secondaryLabelColor
            let labels = NSStackView(views: [name, size])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 2
            let remove = ActionButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil) ?? NSImage()) { [weak self] in
                self?.onRemove?(attachment.id)
            }
            remove.isBordered = false
            remove.isEnabled = enabled
            remove.toolTip = String(format: String(localized: "Remove attachment: %@"), attachment.fileName)
            remove.setAccessibilityLabel(remove.toolTip)
            let capsule = NSStackView(views: [preview, labels, remove])
            capsule.spacing = 4
            capsule.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 4)
            capsule.wantsLayer = true
            capsule.layer?.cornerRadius = 8
            capsule.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            capsule.toolTip = attachment.fileName
            items.addArrangedSubview(capsule)
        }
        isHidden = attachments.isEmpty
    }
}
