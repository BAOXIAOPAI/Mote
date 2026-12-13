import AppKit
import Combine

final class TranslationViewController: NSViewController {
    private var cancellables: Set<AnyCancellable> = []
    private var appleHost: AppleTranslationHost?

    private let minTextHeight: CGFloat = 44
    private let maxTextHeight: CGFloat = 150  // ~8 lines of .body (17pt line × 8 + 12pt container inset)
    private let outputRevealDuration: CFTimeInterval = 0.18

    private var inputHeightConstraint: NSLayoutConstraint!
    private var outputHeightConstraint: NSLayoutConstraint!

    /// Target height for the output slot that's waiting to be applied.
    /// While `isTranslating` is true, new-result height changes are held here
    /// instead of snapping the slot mid-loading — we want the resize to happen
    /// in the same frame as the spinner hide and text reveal, not before.
    private var pendingOutputHeight: CGFloat?

    // Input section
    private var inputPicker: LanguagePopUpButton!
    private var inputCopyButton: CopyFeedbackButton!
    private var inputSpeakButton: NSButton!
    private var inputClearButton: NSButton!
    private var inputPinButton: NSButton!
    private var inputTextView: GrowingTextView!

    // Output section
    private var outputPicker: LanguagePopUpButton!
    private var engineTag: EngineTagView!
    private var outputCopyButton: CopyFeedbackButton!
    private var outputSpeakButton: NSButton!
    private var outputTextView: GrowingTextView!

    // Swap row
    private var swapButton: NSButton!
    private var outputBodySlot: NSView!
    private var errorLabel: NSTextField!
    private var errorContainer: NSView!
    private var progressIndicator: NSProgressIndicator!
    private var progressControls: NSStackView!
    private var langPackHintView: NSView!
    private var langPackHintLabel: NSTextField!

    private var appState: AppState { SharedEnvironment.shared.appState }
    private var manager: TranslationManager { SharedEnvironment.shared.translationManager }
    private var settings: AppSettings { SharedEnvironment.shared.appSettings }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        view = root
        buildLayout()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        appleHost = AppleTranslationHost()
        appleHost?.install(in: view)
        subscribe()
        refreshFromState()
    }

    // MARK: - Layout

    private func buildLayout() {
        let inputSection = makeInputSection()
        let swap = makeSwapRow()
        let outputSection = makeOutputSection()

        let stack = NSStackView(views: [inputSection, swap, outputSection])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.distribution = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
            inputSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            outputSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            swap.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    private func makeInputSection() -> NSView {
        let container = SurfaceCardView(radius: 16)
        container.translatesAutoresizingMaskIntoConstraints = false

        inputPicker = LanguagePopUpButton(languages: SupportedLanguage.sourceLanguages)
        inputPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        inputPicker.onSelect = { [weak self] lang in
            guard let self else { return }
            guard self.appState.sourceLanguage != lang else { return }
            self.appState.sourceLanguage = lang
            self.settings.sourceLanguage = lang
            self.scheduleTranslation()
        }

        inputCopyButton = CopyFeedbackButton { [weak self] in
            self?.copyInputText()
        }
        inputSpeakButton = makeIconButton("speaker.wave.2") { [weak self] in
            self?.speakInputText()
        }
        inputClearButton = makeIconButton("xmark.circle.fill") { [weak self] in
            self?.clearAll()
        }
        inputClearButton.toolTip = String(localized: "Clear")

        inputPinButton = makeIconButton("pin.slash") { [weak self] in
            self?.togglePin()
        }
        updatePinButton(pinned: appState.isPanelPinned)

        let spacer = NSView()
        let header = NSStackView(views: [inputPicker, spacer, inputPinButton, inputClearButton, inputCopyButton, inputSpeakButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        inputTextView = GrowingTextView()
        inputTextView.translatesAutoresizingMaskIntoConstraints = false
        inputTextView.placeholder = String(localized: "Enter text")
        inputTextView.maxVisibleHeight = maxTextHeight
        inputTextView.onTextChange = { [weak self] text in
            guard let self else { return }
            self.appState.inputText = text
        }
        inputTextView.onHeightChange = { [weak self] h in
            guard let self else { return }
            let clamped = min(max(h, self.minTextHeight), self.maxTextHeight)
            self.inputHeightConstraint.constant = clamped
        }

        container.addSubview(header)
        container.addSubview(inputTextView)

        inputHeightConstraint = inputTextView.heightAnchor.constraint(equalToConstant: minTextHeight)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),

            inputTextView.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            inputTextView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            inputTextView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            inputTextView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            inputHeightConstraint,
        ])
        return container
    }

    private func makeSwapRow() -> NSView {
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        swapButton = makeIconButton("arrow.up.arrow.down") { [weak self] in
            self?.swapLanguages()
        }
        swapButton.toolTip = String(localized: "Swap languages")

        container.addSubview(swapButton)

        NSLayoutConstraint.activate([
            container.heightAnchor.constraint(equalToConstant: 34),
            swapButton.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            swapButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
        ])
        return container
    }

    private func makeOutputSection() -> NSView {
        let container = SurfaceCardView(radius: 16)
        container.translatesAutoresizingMaskIntoConstraints = false

        outputPicker = LanguagePopUpButton(languages: SupportedLanguage.targetLanguages)
        outputPicker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        outputPicker.onSelect = { [weak self] lang in
            guard let self else { return }
            guard self.appState.targetLanguage != lang else { return }
            self.appState.targetLanguage = lang
            self.settings.targetLanguage = lang
            self.scheduleTranslation()
        }

        engineTag = EngineTagView()

        outputCopyButton = CopyFeedbackButton { [weak self] in
            self?.copyOutputText()
        }
        outputSpeakButton = makeIconButton("speaker.wave.2") { [weak self] in
            self?.speakOutputText()
        }

        // Keep engine metadata off the language/action row so long localized
        // language names still have room at the compact panel width.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let header = NSStackView(views: [outputPicker, spacer, outputCopyButton, outputSpeakButton])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6
        header.translatesAutoresizingMaskIntoConstraints = false

        outputTextView = GrowingTextView()
        outputTextView.translatesAutoresizingMaskIntoConstraints = false
        outputTextView.isEditable = false
        outputTextView.maxVisibleHeight = maxTextHeight
        outputTextView.onHeightChange = { [weak self] h in
            guard let self else { return }
            let clamped = min(max(h, self.minTextHeight), self.maxTextHeight)
            // While loading, park the new size and let the reveal step apply it.
            // Resizing now would shuffle the spinner against an invisible body.
            if self.appState.isTranslating {
                self.pendingOutputHeight = clamped
            } else {
                self.outputHeightConstraint.constant = clamped
            }
        }
        outputHeightConstraint = outputTextView.heightAnchor.constraint(equalToConstant: minTextHeight)
        outputHeightConstraint.isActive = true

        progressIndicator = NSProgressIndicator()
        progressIndicator.style = .spinning
        progressIndicator.controlSize = .small
        progressIndicator.isIndeterminate = true
        let stopButton = IconPillButton()
        stopButton.title = String(localized: "Stop")
        stopButton.target = self
        stopButton.action = #selector(stopTranslation)
        stopButton.idleFill = true
        stopButton.translatesAutoresizingMaskIntoConstraints = false
        stopButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 62).isActive = true
        stopButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        stopButton.controlSize = .small
        stopButton.setAccessibilityLabel(String(localized: "Stop Translation"))
        progressControls = NSStackView(views: [progressIndicator, stopButton])
        progressControls.orientation = .horizontal
        progressControls.alignment = .centerY
        progressControls.spacing = 8
        progressControls.translatesAutoresizingMaskIntoConstraints = false

        errorLabel = NSTextField(labelWithString: "")
        errorLabel.font = .preferredFont(forTextStyle: .body)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 0
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        // Wrap the error label with the same visual inset as the text view so
        // error messages line up with regular translation output.
        errorContainer = NSView()
        errorContainer.translatesAutoresizingMaskIntoConstraints = false
        errorContainer.addSubview(errorLabel)
        NSLayoutConstraint.activate([
            errorLabel.leadingAnchor.constraint(equalTo: errorContainer.leadingAnchor, constant: 12),
            errorLabel.trailingAnchor.constraint(equalTo: errorContainer.trailingAnchor, constant: -12),
            errorLabel.topAnchor.constraint(equalTo: errorContainer.topAnchor, constant: 6),
            errorLabel.bottomAnchor.constraint(equalTo: errorContainer.bottomAnchor, constant: -6),
        ])

        langPackHintView = makeLangPackHintView()
        langPackHintView.translatesAutoresizingMaskIntoConstraints = false

        outputBodySlot = NSView()
        outputBodySlot.translatesAutoresizingMaskIntoConstraints = false

        // Reserve one line of height in every state so swapping bodies
        // (loading spinner ↔ output text ↔ error) doesn't pop vertically.
        outputBodySlot.heightAnchor.constraint(greaterThanOrEqualToConstant: minTextHeight).isActive = true

        container.addSubview(header)
        container.addSubview(outputBodySlot)
        container.addSubview(engineTag)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.topAnchor, constant: 10),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),

            outputBodySlot.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            outputBodySlot.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
            outputBodySlot.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
            engineTag.topAnchor.constraint(equalTo: outputBodySlot.bottomAnchor, constant: 6),
            engineTag.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            engineTag.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),
            engineTag.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])
        return container
    }

    private func makeLangPackHintView() -> NSView {
        let text = NSTextField(labelWithString: String(localized: "Language pack not installed."))
        text.font = .preferredFont(forTextStyle: .body)
        text.textColor = .secondaryLabelColor
        text.lineBreakMode = .byWordWrapping
        text.maximumNumberOfLines = 0
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        text.translatesAutoresizingMaskIntoConstraints = false
        langPackHintLabel = text

        let button = NSButton(title: String(localized: "Go to download →"), target: self, action: #selector(openTranslationSettings))
        button.bezelStyle = .inline
        button.isBordered = false
        button.contentTintColor = .linkColor
        button.translatesAutoresizingMaskIntoConstraints = false

        // A separate action line allows long localized errors to wrap inside
        // the card rather than forcing the compact panel wider.
        let stack = NSStackView(views: [text, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Mirror the text view's visual inset (textContainerInset 8 + line
        // fragment padding 4 = 12pt horizontal, 6pt vertical) so the hint's
        // leading edge lines up with translation output text instead of
        // hugging the panel edge.
        let wrapper = NSView()
        wrapper.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -12),
            text.widthAnchor.constraint(equalTo: stack.widthAnchor),
            button.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 6),
            stack.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -6),
        ])
        return wrapper
    }

    // MARK: - Buttons / helpers

    private func makeIconButton(_ systemName: String, action: @escaping () -> Void) -> NSButton {
        let button = ActionButton(image: NSImage(systemSymbolName: systemName, accessibilityDescription: nil) ?? NSImage(), action: action)
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.contentTintColor = .secondaryLabelColor
        button.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 28),
            button.heightAnchor.constraint(equalToConstant: 28),
        ])
        return button
    }

    // MARK: - Subscribe

    private func subscribe() {
        let state = appState

        state.$inputText
            .removeDuplicates()
            .sink { [weak self] text in
                guard let self else { return }
                if self.inputTextView.text != text {
                    self.inputTextView.text = text
                }
                self.inputCopyButton.isEnabled = !text.isEmpty
                self.inputSpeakButton.isEnabled = !text.isEmpty
                // @Published fires in willSet, so appState.inputText is still the old value here —
                // pass the fresh text through to avoid a stale read.
                self.updateClearButtonState(input: text)
                self.scheduleTranslation()
            }
            .store(in: &cancellables)

        state.$outputText
            .removeDuplicates()
            .sink { [weak self] text in
                guard let self else { return }
                if self.outputTextView.text != text {
                    self.outputTextView.text = text
                }
                self.outputCopyButton.isEnabled = !text.isEmpty
                self.outputSpeakButton.isEnabled = !text.isEmpty
                self.updateClearButtonState(output: text)
                self.updateOutputVisibility()
            }
            .store(in: &cancellables)

        state.$isTranslating
            .sink { [weak self] translating in
                guard let self else { return }
                // The swap button stays enabled while translating: clicking it
                // mid-flight re-translates the current input in the reversed
                // direction (see `swapLanguages`), rather than being locked out.
                self.outputCopyButton.isEnabled = !translating && !self.appState.outputText.isEmpty
                self.outputSpeakButton.isEnabled = !translating && !self.appState.outputText.isEmpty
                if translating {
                    self.updateOutputVisibility(isTranslatingOverride: true)
                } else {
                    self.revealOutput()
                }
            }
            .store(in: &cancellables)

        state.$error
            .removeDuplicates()
            .sink { [weak self] _ in
                // Don't fight the reveal animation: if `isTranslating` is also
                // transitioning this same tick, it will call
                // `updateOutputVisibility` with the fresh flag already.
                DispatchQueue.main.async { self?.updateOutputVisibility() }
            }
            .store(in: &cancellables)

        state.$sourceLanguage
            .removeDuplicates()
            .sink { [weak self] lang in
                self?.inputPicker.select(lang)
            }
            .store(in: &cancellables)

        state.$targetLanguage
            .removeDuplicates()
            .sink { [weak self] lang in
                self?.outputPicker.select(lang)
            }
            .store(in: &cancellables)

        state.$currentEngineType
            .removeDuplicates()
            .sink { [weak self] engineType in
                self?.updateEngineIndicator(engineType)
            }
            .store(in: &cancellables)

        state.$isPanelPinned
            .removeDuplicates()
            .sink { [weak self] pinned in
                self?.updatePinButton(pinned: pinned)
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(settings.$engineList, settings.$enabledEngines)
            .map { order, enabled in order.filter { enabled.contains($0) } }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] active in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.appState.isReplayingContent, self.settings.activeEngines == active else { return }
                    // Changing settings is not a request to send an existing
                    // draft or restored history entry to an AI provider.
                    if active.contains(.ai), !self.appState.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if self.appState.isTranslating { self.stopTranslation() }
                        return
                    }
                    if let first = active.first { self.appState.currentEngineType = first }
                    self.manager.translateWithDebounce(appState: self.appState)
                }
            }
            .store(in: &cancellables)

        settings.$engineTimeoutSeconds
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.settings.isEnabled(.ai), !self.appState.isReplayingContent else { return }
                    self.manager.translateWithDebounce(appState: self.appState)
                }
            }
            .store(in: &cancellables)
    }

    private func refreshFromState() {
        inputTextView.text = appState.inputText
        outputTextView.text = appState.outputText
        inputPicker.select(appState.sourceLanguage)
        outputPicker.select(appState.targetLanguage)
        updateEngineIndicator(appState.currentEngineType)
        updateOutputVisibility()
        inputCopyButton.isEnabled = !appState.inputText.isEmpty
        inputSpeakButton.isEnabled = !appState.inputText.isEmpty
        outputCopyButton.isEnabled = !appState.outputText.isEmpty
        outputSpeakButton.isEnabled = !appState.outputText.isEmpty
        updateClearButtonState()
    }

    private func updateClearButtonState(input: String? = nil, output: String? = nil) {
        let hasInput = !(input ?? appState.inputText).isEmpty
        let hasOutput = !(output ?? appState.outputText).isEmpty
        inputClearButton.isEnabled = hasInput || hasOutput
    }

    private func clearAll() {
        manager.cancelTranslation()
        appState.clearContent()
        appState.isTranslating = false
        view.window?.makeFirstResponder(inputTextView.textView)
    }

    @objc private func stopTranslation() {
        manager.cancelTranslation()
        appState.outputText = ""
        appState.error = nil
        appState.isTranslating = false
    }

    /// Give the input text view first-responder status and park the caret at
    /// the end of the current text. Used when the Translate tab becomes
    /// active so the user can keep typing without an extra click.
    /// Deferred to the next runloop tick — the view may still be mid-swap
    /// into the container when the caller fires this, so `view.window`
    /// can be nil until AppKit finishes wiring the hierarchy.
    func focusInputAtEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.view.window else { return }
            window.makeFirstResponder(self.inputTextView.textView)
            let length = (self.inputTextView.text as NSString).length
            self.inputTextView.textView.setSelectedRange(NSRange(location: length, length: 0))
        }
    }

    private func togglePin() {
        appState.isPanelPinned.toggle()
    }

    private func updatePinButton(pinned: Bool) {
        let symbol = pinned ? "pin.fill" : "pin.slash"
        inputPinButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        inputPinButton.toolTip = pinned
            ? String(localized: "Unpin panel (allow auto-close)")
            : String(localized: "Pin panel (keep open until manually closed)")
        inputPinButton.contentTintColor = pinned ? .controlAccentColor : .secondaryLabelColor
        inputPinButton.setAccessibilityLabel(inputPinButton.toolTip)
    }

    private func updateOutputVisibility(isTranslatingOverride: Bool? = nil) {
        // `@Published` fires in willSet, so `appState.isTranslating` read from
        // inside the isTranslating sink is still the stale previous value.
        // Callers that are reacting to that sink must pass the fresh value
        // through explicitly; everyone else can fall back to the stored one.
        let isTranslating = isTranslatingOverride ?? appState.isTranslating
        let error = appState.error

        // Pick the "resting" body — what drives slot height. Spinner is an
        // overlay (not a body) so swapping loading→content doesn't change
        // the slot's height.
        let restingBody: NSView
        if let error {
            switch error {
            case .languagePackNotInstalled:
                langPackHintLabel.stringValue = error.localizedMessage
                restingBody = langPackHintView
            default:
                errorLabel.stringValue = error.localizedMessage
                restingBody = errorContainer
            }
        } else {
            restingBody = outputTextView
        }

        for sub in outputBodySlot.subviews where sub !== restingBody && sub !== progressControls {
            sub.removeFromSuperview()
        }

        if restingBody.superview !== outputBodySlot {
            restingBody.translatesAutoresizingMaskIntoConstraints = false
            outputBodySlot.addSubview(restingBody, positioned: .below, relativeTo: nil)
            NSLayoutConstraint.activate([
                restingBody.topAnchor.constraint(equalTo: outputBodySlot.topAnchor),
                restingBody.bottomAnchor.constraint(equalTo: outputBodySlot.bottomAnchor),
                restingBody.leadingAnchor.constraint(equalTo: outputBodySlot.leadingAnchor),
                restingBody.trailingAnchor.constraint(equalTo: outputBodySlot.trailingAnchor),
            ])
        }

        if isTranslating {
            if progressControls.superview !== outputBodySlot {
                outputBodySlot.addSubview(progressControls, positioned: .above, relativeTo: restingBody)
                NSLayoutConstraint.activate([
                    progressControls.centerXAnchor.constraint(equalTo: outputBodySlot.centerXAnchor),
                    progressControls.centerYAnchor.constraint(equalTo: outputBodySlot.centerYAnchor),
                ])
            }
            progressIndicator.startAnimation(nil)
            restingBody.alphaValue = 0
        } else {
            progressIndicator.stopAnimation(nil)
            progressControls.removeFromSuperview()
            restingBody.alphaValue = 1
        }

        view.needsLayout = true
    }

    /// Flip from loading to settled: resize the slot to fit the new result,
    /// drop the spinner, and fade the body in — all within one animation so
    /// they read as a single "result appeared" moment rather than a chain of
    /// pops. Called when `isTranslating` transitions true → false.
    private func revealOutput() {
        let pending = pendingOutputHeight
        pendingOutputHeight = nil

        let heightNeedsChange = pending != nil && pending != outputHeightConstraint.constant

        if heightNeedsChange, let pending {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = outputRevealDuration
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                context.allowsImplicitAnimation = true
                self.outputHeightConstraint.animator().constant = pending
                self.updateOutputVisibility(isTranslatingOverride: false)
                self.view.layoutSubtreeIfNeeded()
            }
        } else {
            updateOutputVisibility(isTranslatingOverride: false)
        }
    }

    private func updateEngineIndicator(_ engineType: TranslationEngineType) {
        engineTag.configure(engineType)
    }

    /// Kick off a debounced translation on the next runloop tick. Deferred
    /// because @Published fires in `willSet` — reading appState mid-sink would
    /// see the old value. Also skips while restoring a history row, so the
    /// fill doesn't bounce back through the engine chain.
    private func scheduleTranslation() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.appState.isReplayingContent { return }
            self.manager.translateWithDebounce(appState: self.appState)
        }
    }

    // MARK: - Actions

    private func swapLanguages() {
        let oldSource = appState.sourceLanguage
        let oldTarget = appState.targetLanguage

        let resolvedSource: SupportedLanguage
        if oldSource == .auto {
            resolvedSource = SupportedLanguage.detect(in: appState.inputText)
        } else {
            resolvedSource = oldSource
        }

        appState.sourceLanguage = oldTarget
        appState.targetLanguage = resolvedSource
        settings.sourceLanguage = oldTarget
        settings.targetLanguage = resolvedSource

        // Without a current result (including after Stop), only reverse the
        // languages. Do not replace the source with stale or empty output.
        if appState.isTranslating || appState.outputText.isEmpty {
            manager.translateWithDebounce(appState: appState)
            return
        }

        // The swap starts a new conversation in the reverse direction, so
        // don't fold the upcoming result into the previous history row.
        manager.endCurrentSession()

        // Move output → input. When the texts differ the $inputText sink will
        // pick this up; when they happen to match (e.g. user typed "你好" with
        // EN→ZH so output is also "你好"), removeDuplicates would swallow it.
        appState.inputText = appState.outputText
        manager.translateWithDebounce(appState: appState)
    }

    @objc private func openTranslationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension?Translate") {
            NSWorkspace.shared.open(url)
        }
    }

    private func copyInputText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(appState.inputText, forType: .string)
    }

    private func copyOutputText() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(appState.outputText, forType: .string)
    }

    /// Panel-level ⌘C shortcut: when the user hasn't actively selected any
    /// text, treat ⌘C as "copy the translation result" (same as clicking the
    /// output's copy button). Routed through `performClick` so the press
    /// bounce + green-check flash fire too — without that flash the user
    /// has no signal the copy happened. Bails on:
    /// - a translation in flight (the visible spinner hides the stale prior
    ///   result; copying that would mislead the user into thinking they got
    ///   the new translation),
    /// - any real text selection in either box (selection-copy must win),
    /// - IME composition in the input field (marked text isn't "selected",
    ///   so without this check ⌘C would steal the keystroke from the IME).
    func handleGlobalCopyShortcut() -> Bool {
        guard isViewLoaded,
              !appState.outputText.isEmpty,
              !appState.isTranslating else { return false }
        if inputTextView.textView.hasMarkedText() { return false }
        if inputTextView.textView.selectedRange().length > 0 { return false }
        if outputTextView.textView.selectedRange().length > 0 { return false }
        outputCopyButton.performClick(nil)
        return true
    }

    private func speakInputText() {
        let language: SupportedLanguage
        if appState.sourceLanguage == .auto {
            language = SupportedLanguage.detect(in: appState.inputText)
        } else {
            language = appState.sourceLanguage
        }
        TTSService.shared.speak(text: appState.inputText, language: language)
    }

    private func speakOutputText() {
        TTSService.shared.speak(text: appState.outputText, language: appState.targetLanguage)
    }
}

