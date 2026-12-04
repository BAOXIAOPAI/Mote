import AppKit
import Combine
import KeyboardShortcuts
import ServiceManagement

/// Settings tab: a single flat form with Launch/Shortcut/Timeout rows at the
/// top, followed by the engine list which extends to the panel bottom so the
/// list itself carries any overflow scrolling instead of the whole page.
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
        // Slim the shortcut pill down so it visually matches the width budget
        // of the 52pt timeout pill instead of stretching across the full row.
        recorderPill.widthAnchor.constraint(equalToConstant: 88).isActive = true

        let launchRow = labeledRow(title: String(localized: "Launch at Login"), control: launchToggle)
        let shortcutRow = labeledRow(title: String(localized: "Toggle Panel"), control: recorderPill)
        let timeoutRow = labeledRow(title: String(localized: "Apple / Google timeout"), control: makeTimeoutControl())
        let aiButton = NSButton(title: String(localized: "Configure…"), target: self, action: #selector(openAISettings))
        aiButton.bezelStyle = .rounded
        aiButton.controlSize = .small
        let aiRow = labeledRow(title: String(localized: "AI settings"), control: aiButton)

        let enginesView = engineSettingsVC.view
        enginesView.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(launchRow)
        view.addSubview(shortcutRow)
        view.addSubview(timeoutRow)
        view.addSubview(aiRow)
        view.addSubview(enginesView)

        let sideInset: CGFloat = 12

        NSLayoutConstraint.activate([
            launchRow.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            launchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: sideInset),
            launchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -sideInset),

            timeoutRow.topAnchor.constraint(equalTo: launchRow.bottomAnchor),
            timeoutRow.leadingAnchor.constraint(equalTo: launchRow.leadingAnchor),
            timeoutRow.trailingAnchor.constraint(equalTo: launchRow.trailingAnchor),

            shortcutRow.topAnchor.constraint(equalTo: timeoutRow.bottomAnchor),
            shortcutRow.leadingAnchor.constraint(equalTo: launchRow.leadingAnchor),
            shortcutRow.trailingAnchor.constraint(equalTo: launchRow.trailingAnchor),

            aiRow.topAnchor.constraint(equalTo: shortcutRow.bottomAnchor),
            aiRow.leadingAnchor.constraint(equalTo: launchRow.leadingAnchor),
            aiRow.trailingAnchor.constraint(equalTo: launchRow.trailingAnchor),

            // Engine section: pinned under the AI settings row and stretched to
            // the panel bottom (minus a small cosmetic pad). The engine box
            // inside owns its own scroll view, so any overflow happens there.
            enginesView.topAnchor.constraint(equalTo: aiRow.bottomAnchor, constant: 10),
            enginesView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: sideInset),
            enginesView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -sideInset),
            enginesView.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),

            view.heightAnchor.constraint(equalToConstant: 280),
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

    /// Row with the title flush-left and the control sitting right after it.
    /// Row leading edge matches the History tab's search field (view + 12).
    private func labeledRow(title: String, control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .preferredFont(forTextStyle: .body)
        label.translatesAutoresizingMaskIntoConstraints = false

        control.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        container.addSubview(control)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 28),
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 10),
            control.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            control.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
        ])
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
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
