import AppKit
import Combine
import KeyboardShortcuts
import ServiceManagement

/// Layout shared by the panel and the standalone settings windows.
@MainActor
enum SettingsFormLayout {
    static func windowContent(size: NSSize) -> NSView {
        SettingsWindowContent(frame: NSRect(origin: .zero, size: size))
    }

    static func column(_ children: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: children)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        for child in children {
            child.translatesAutoresizingMaskIntoConstraints = false
            child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    static func group(_ children: [NSView], spacing: CGFloat = 10, verticalInset: CGFloat = 12) -> NSView {
        let card = SurfaceCardView(radius: 16)
        card.translatesAutoresizingMaskIntoConstraints = false
        let stack = column(children, spacing: spacing)
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: verticalInset),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -verticalInset),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
        ])
        return card
    }

    static func scrollForm(_ content: NSView, inset: CGFloat) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let document = SettingsDocumentView()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        document.addSubview(content)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            content.topAnchor.constraint(equalTo: document.topAnchor, constant: inset),
            content.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset),
            content.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
        ])
        return scroll
    }

    static func input(_ field: NSView) -> NSView {
        if let text = field as? NSTextField {
            text.isBezeled = false
            text.isBordered = false
            text.drawsBackground = false
        }
        let surface = SurfaceCardView(radius: 10)
        surface.translatesAutoresizingMaskIntoConstraints = false
        field.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -10),
            field.topAnchor.constraint(equalTo: surface.topAnchor, constant: 6),
            field.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -6),
        ])
        return surface
    }

    static func button(_ title: String, target: AnyObject, action: Selector, primary: Bool = false) -> NSButton {
        let button = IconPillButton()
        button.title = title
        button.target = target
        button.action = action
        button.idleFill = true
        button.prominent = primary
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.heightAnchor.constraint(equalToConstant: 30),
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil(button.intrinsicContentSize.width) + 20),
        ])
        return button
    }
}

private final class SettingsDocumentView: NSView {
    override var isFlipped: Bool { true }
}

private final class SettingsWindowContent: NSView {
    override var isOpaque: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

final class SettingsViewController: NSViewController {
    private var launchToggle: NSButton!
    private var timeoutField: NSTextField!
    private let engineSettingsVC = EngineSettingsViewController()
    private var cancellables: Set<AnyCancellable> = []

    private var settings: AppSettings { SharedEnvironment.shared.appSettings }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(engineSettingsVC)
        applyTimeout(settings.engineTimeoutSeconds)
        // Mirror external writes (e.g. the setter clamping an out-of-range
        // entry) back into the field so the UI doesn't get out of sync with
        // the stored value.
        settings.$engineTimeoutSeconds
            .sink { [weak self] value in
                DispatchQueue.main.async { [weak self] in self?.applyTimeout(value) }
            }
            .store(in: &cancellables)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        launchToggle.state = SMAppService.mainApp.status == .enabled ? .on : .off
        applyTimeout(settings.engineTimeoutSeconds)
    }

    // MARK: - Layout

    private func buildLayout() {
        launchToggle = NSButton(checkboxWithTitle: "", target: self, action: #selector(launchToggled))
        launchToggle.controlSize = .small

        let recorder = KeyboardShortcuts.RecorderCocoa(for: .togglePanel)
        let recorderPill = RecorderPillBox(recorder: recorder)
        recorderPill.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true

        let launchRow = labeledRow(title: String(localized: "Launch at Login"), control: launchToggle)
        let shortcutRow = labeledRow(title: String(localized: "Toggle Panel"), control: recorderPill)
        let timeoutRow = labeledRow(title: String(localized: "Apple / Google timeout"), control: makeTimeoutControl())
        let aiButton = SettingsFormLayout.button(String(localized: "Configure…"), target: self, action: #selector(openAISettings))
        aiButton.controlSize = .small
        let aiRow = labeledRow(title: String(localized: "AI settings"), control: aiButton)

        let rows = [launchRow, timeoutRow, shortcutRow, aiRow]
        let general = SettingsFormLayout.group(rows, spacing: 2, verticalInset: 6)
        let page = SettingsFormLayout.column([general, engineSettingsVC.view], spacing: 12)
        let scroll = SettingsFormLayout.scrollForm(page, inset: 12)
        view.addSubview(scroll)
        // The panel asks for fittingSize, but a shorter host can still scroll.
        let naturalHeight = scroll.heightAnchor.constraint(equalTo: page.heightAnchor, constant: 24)
        naturalHeight.priority = .defaultLow
        NSLayoutConstraint.activate([
            naturalHeight,
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func makeTimeoutControl() -> NSView {
        timeoutField = NSTextField()
        timeoutField.alignment = .center
        timeoutField.controlSize = .small
        timeoutField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        timeoutField.isBezeled = false
        timeoutField.isBordered = false
        timeoutField.drawsBackground = false
        timeoutField.focusRingType = .none
        timeoutField.translatesAutoresizingMaskIntoConstraints = false
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = NSNumber(value: AppSettings.minEngineTimeoutSeconds)
        formatter.maximum = NSNumber(value: 300)
        formatter.allowsFloats = false
        timeoutField.formatter = formatter
        timeoutField.target = self
        timeoutField.action = #selector(timeoutFieldChanged)

        let pill = PillFieldBox(field: timeoutField)
        pill.widthAnchor.constraint(equalToConstant: 52).isActive = true

        let unitLabel = NSTextField(labelWithString: String(localized: "seconds"))
        unitLabel.textColor = .secondaryLabelColor

        let row = NSStackView(views: [pill, unitLabel])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    private func applyTimeout(_ seconds: Int) {
        guard let field = timeoutField else { return }
        if field.integerValue != seconds { field.integerValue = seconds }
    }

    private func labeledRow(title: String, control: NSView) -> NSView {
        let label = NSTextField(wrappingLabelWithString: title)
        label.font = .preferredFont(forTextStyle: .body)
        label.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        container.addSubview(control)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 4),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 10),
            control.topAnchor.constraint(greaterThanOrEqualTo: container.topAnchor, constant: 3),
            control.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return container
    }

    // MARK: - Actions

    @objc private func openAISettings() {
        AISettingsViewController.show()
    }

    @objc private func launchToggled() {
        let enabled = launchToggle.state == .on
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            launchToggle.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
    }

    @objc private func timeoutFieldChanged() {
        let value = max(AppSettings.minEngineTimeoutSeconds, timeoutField.integerValue)
        settings.engineTimeoutSeconds = value
    }
}
