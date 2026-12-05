import AppKit
import Testing
@testable import LightAIBar

@MainActor
struct PillControlTests {
    @Test func trackingOwnersRespondToAppKitObjectiveCSelectors() throws {
        let window = HoverTestWindow()
        let button = IconPillButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        let popup = CapsulePopUpButton(frame: NSRect(x: 0, y: 40, width: 120, height: 28), pullsDown: false)
        let segmented = ModernSegmentedControl(labels: ["快问", "翻译"])
        let selectors = [#selector(NSResponder.mouseEntered(with:)),
                         #selector(NSResponder.mouseMoved(with:)), #selector(NSResponder.mouseExited(with:))]
        for view in [button, popup, segmented] as [NSView] {
            window.contentView?.addSubview(view)
            let owner = try tracker(for: view)
            for selector in selectors { try #require(owner.responds(to: selector)) }
        }
        let owner = try tracker(for: button)
        window.movePointer(over: button)
        owner.perform(selectors[0], with: try mouseEvent(.mouseEntered))
        #expect(fillAlpha(button) > 0)
        owner.perform(selectors[1], with: try mouseEvent(.mouseMoved, in: window))
        window.pointer = NSPoint(x: -1, y: -1)
        owner.perform(selectors[2], with: try mouseEvent(.mouseExited))
        #expect(fillAlpha(button) == 0)
    }

    @Test func actionButtonFillRequiresExplicitStyling() {
        _ = NSApplication.shared
        let button = IconPillButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        button.layout()
        button.state = .on
        button.layout()
        #expect(fillAlpha(button) == 0)

        button.isActive = true
        #expect(fillAlpha(button) > 0)
        button.isActive = false
        #expect(fillAlpha(button) == 0)
        button.idleFill = true
        #expect(fillAlpha(button) > 0)
        button.prominent = true
        #expect(fillAlpha(button) == 1)
    }

    @Test func actionButtonClearsHoverOnExitHideAndWindowChanges() throws {
        let window = HoverTestWindow()
        let container = try #require(window.contentView)
        let button = IconPillButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        container.addSubview(button)
        let tracking = try tracker(for: button)
        let enter = try mouseEvent(.mouseEntered)

        window.movePointer(over: button)
        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) > 0)
        window.pointer = NSPoint(x: -1, y: -1)
        tracking.mouseExited(with: try mouseEvent(.mouseExited))
        #expect(fillAlpha(button) == 0)
        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) == 0)

        window.movePointer(over: button)
        tracking.mouseEntered(with: enter)
        container.isHidden = true
        #expect(fillAlpha(button) == 0)
        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) == 0)
        container.isHidden = false

        tracking.mouseEntered(with: enter)
        button.isEnabled = false
        #expect(fillAlpha(button) == 0)
        tracking.mouseEntered(with: enter)
        button.isEnabled = true
        #expect(fillAlpha(button) == 0)

        tracking.mouseEntered(with: enter)
        let otherWindow = HoverTestWindow()
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: otherWindow)
        #expect(fillAlpha(button) > 0)
        window.key = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        #expect(fillAlpha(button) == 0)
        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) == 0)
        window.key = true

        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) > 0)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(fillAlpha(button) == 0)

        tracking.mouseEntered(with: enter)
        #expect(fillAlpha(button) > 0)
        button.removeFromSuperview()
        #expect(fillAlpha(button) == 0)
    }

    @Test func segmentedControlDrawsOneSelectionAndOneTransientHover() throws {
        let window = HoverTestWindow()
        let control = ModernSegmentedControl(labels: ["快问", "翻译", "历史", "设置"])
        control.frame = NSRect(x: 0, y: 40, width: 300, height: 30)
        window.contentView?.addSubview(control)
        control.layout()
        let buttons = control.subviews.compactMap { $0 as? NSButton }
        #expect(buttons.count == 4)
        let surfaces = control.subviews.filter { !($0 is NSButton) }
        let hover = try #require(surfaces.first { $0.isHidden })
        let selection = try #require(surfaces.first { !$0.isHidden })
        let tracking = try tracker(for: control)
        #expect(selection.frame == buttons[0].frame)

        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let theme = try #require(NSAppearance(named: appearance))
            control.appearance = theme
            control.updateLayer()
            #expect(fillAlpha(control) > 0)
            #expect(fillAlpha(selection) > fillAlpha(hover))
            #expect(fillAlpha(hover) < 0.1)
            var labelBrightness: CGFloat = 0
            theme.performAsCurrentDrawingAppearance {
                labelBrightness = buttons[1].contentTintColor?.usingColorSpace(.sRGB)?.redComponent ?? 0
            }
            if appearance == .aqua {
                #expect(fillAlpha(selection) == 1)
                #expect((selection.layer?.shadowOpacity ?? 0) > 0)
                #expect(labelBrightness < 0.45)
            } else {
                #expect(labelBrightness > 0.65)
            }
        }

        let enter = try mouseEvent(.mouseEntered)
        window.movePointer(over: buttons[0])
        tracking.mouseEntered(with: enter)
        #expect(hover.isHidden)

        window.movePointer(over: buttons[1])
        tracking.mouseMoved(with: try mouseEvent(.mouseMoved, in: window))
        #expect(!hover.isHidden)
        #expect(buttons[1].frame.contains(hover.frame))
        var selectedTabs: [Int] = []
        control.onSelectionChange = { selectedTabs.append($0) }
        buttons[1].performClick(nil)
        #expect(selectedTabs == [1])
        #expect(control.selectedSegment == 1)
        #expect(hover.isHidden)

        window.movePointer(over: buttons[2])
        tracking.mouseEntered(with: enter)
        #expect(!hover.isHidden)
        #expect(buttons[2].frame.contains(hover.frame))
        window.pointer = NSPoint(x: -1, y: -1)
        tracking.mouseExited(with: try mouseEvent(.mouseExited))
        #expect(hover.isHidden)

        window.movePointer(over: buttons[2])
        tracking.mouseEntered(with: enter)
        #expect(!hover.isHidden)
        control.isHidden = true
        #expect(hover.isHidden)
        control.isHidden = false
        window.pointer = NSPoint(x: -1, y: -1)
        control.selectedSegment = 0
        control.layout()
        #expect(selection.frame == buttons[0].frame)
        #expect(hover.isHidden)
        #expect(selectedTabs == [1])
        for (index, button) in buttons.enumerated() {
            #expect(!(button is IconPillButton))
            #expect(fillAlpha(button) == 0)
            #expect((button.accessibilityValue() as? Int) == (index == 0 ? 1 : 0))
        }
    }

    @Test func pointerRecheckClearsMissingExitInBothControls() async throws {
        let window = HoverTestWindow()
        let control = ModernSegmentedControl(labels: ["快问", "翻译"])
        control.frame = NSRect(x: 0, y: 40, width: 300, height: 30)
        let button = IconPillButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        window.contentView?.addSubview(control)
        window.contentView?.addSubview(button)
        control.layout()
        let hover = try #require(control.subviews.first { $0.isHidden })
        let lastTab = try #require(control.subviews.compactMap { $0 as? NSButton }.last)
        let enter = try mouseEvent(.mouseEntered)

        window.movePointer(over: button)
        try tracker(for: button).mouseEntered(with: enter)
        #expect(fillAlpha(button) > 0)
        window.movePointer(over: lastTab)
        try tracker(for: control).mouseEntered(with: enter)
        #expect(!hover.isHidden)
        window.pointer = NSPoint(x: -1, y: -1)

        // No exit events are delivered during this simulated jump out of the window.
        let deadline = ContinuousClock.now + .seconds(1)
        while (fillAlpha(button) > 0 || !hover.isHidden) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fillAlpha(button) == 0)
        #expect(hover.isHidden)
    }

    private func tracker(for view: NSView) throws -> PointerHover {
        try #require(view.trackingAreas.compactMap { $0.owner as? PointerHover }.first)
    }

    private func fillAlpha(_ view: NSView) -> CGFloat { view.layer?.backgroundColor?.alpha ?? 0 }

    private func mouseEvent(_ type: NSEvent.EventType) throws -> NSEvent {
        try #require(NSEvent.enterExitEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

    private func mouseEvent(_ type: NSEvent.EventType, in window: HoverTestWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: window.pointer, modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                       clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }
}

@MainActor
private final class HoverTestWindow: NSWindow {
    var pointer = NSPoint(x: -1, y: -1)
    var key = true
    override var isKeyWindow: Bool { key }
    override var isVisible: Bool { true }
    override var mouseLocationOutsideOfEventStream: NSPoint { pointer }

    init() {
        _ = NSApplication.shared
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 100), styleMask: .borderless,
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
    }

    func movePointer(over view: NSView) {
        pointer = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }
}
