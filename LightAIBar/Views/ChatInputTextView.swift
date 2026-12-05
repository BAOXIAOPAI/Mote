import AppKit

/// Keep ordinary text/IME handling native, intercepting only image and file input.
final class ChatInputTextView: NSTextView {
    var onAttachmentPaste: ((NSPasteboard) -> Bool)?
    var canAcceptAttachment: ((NSPasteboard) -> Bool)?
    var placeholder = "" {
        didSet { needsDisplay = true }
    }

    override var string: String {
        didSet { needsDisplay = true }
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = textContainerOrigin
        let rect = NSRect(x: origin.x + padding, y: origin.y,
                          width: max(0, bounds.width - 2 * (origin.x + padding)),
                          height: max(0, bounds.height - origin.y))
        (placeholder as NSString).draw(in: rect, withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 13),
            .foregroundColor: NSColor.placeholderTextColor,
            .paragraphStyle: paragraph,
        ])
    }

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
        if hasAttachmentTransfer(sender) { return acceptsAttachments(sender) ? .copy : [] }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if hasAttachmentTransfer(sender) { return acceptsAttachments(sender) ? .copy : [] }
        return super.draggingUpdated(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard isEditable else { return false }
        if hasAttachmentTransfer(sender) { return onAttachmentPaste?(sender.draggingPasteboard) ?? false }
        return super.performDragOperation(sender)
    }

    private func hasAttachmentTransfer(_ sender: any NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil
    }

    private func acceptsAttachments(_ sender: any NSDraggingInfo) -> Bool {
        isEditable && hasAttachmentTransfer(sender)
            && (canAcceptAttachment?(sender.draggingPasteboard) ?? true)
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
        hasVerticalScroller = false
        scrollerStyle = .overlay
        autohidesScrollers = true
        items.orientation = .horizontal
        items.alignment = .centerY
        items.spacing = 8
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
                preview.widthAnchor.constraint(equalToConstant: attachment.type == .image ? 44 : 20),
                preview.heightAnchor.constraint(equalToConstant: 40),
            ])
            preview.setAccessibilityLabel(attachment.fileName)
            let name = NSTextField(labelWithString: attachment.fileName)
            name.font = .systemFont(ofSize: 11)
            name.lineBreakMode = .byTruncatingMiddle
            name.maximumNumberOfLines = 1
            name.widthAnchor.constraint(lessThanOrEqualToConstant: 100).isActive = true
            name.toolTip = attachment.fileName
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
            remove.symbolConfiguration = .init(pointSize: 11, weight: .medium)
            remove.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                remove.widthAnchor.constraint(equalToConstant: 22),
                remove.heightAnchor.constraint(equalToConstant: 24),
            ])
            remove.toolTip = String(format: String(localized: "Remove attachment: %@"), attachment.fileName)
            remove.setAccessibilityLabel(remove.toolTip)
            let content = NSStackView(views: [preview, labels, remove])
            content.spacing = 6
            content.alignment = .centerY
            content.translatesAutoresizingMaskIntoConstraints = false
            let capsule = SurfaceCardView(radius: 10)
            capsule.translatesAutoresizingMaskIntoConstraints = false
            capsule.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: 8),
                content.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -6),
                content.topAnchor.constraint(equalTo: capsule.topAnchor, constant: 6),
                content.bottomAnchor.constraint(equalTo: capsule.bottomAnchor, constant: -6),
            ])
            capsule.toolTip = attachment.fileName
            items.addArrangedSubview(capsule)
        }
        isHidden = attachments.isEmpty
    }
}
