import AppKit
import SwiftData

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var statusBarController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appState = AppState()
        let manager = TranslationManager()
        let settings = AppSettings()

        let container: ModelContainer
        do {
            let storeURL = Self.resolveStoreURL()
            let config = ModelConfiguration(url: storeURL)
            container = try ModelContainer(for: TranslationRecord.self, ChatConversation.self, configurations: config)
        } catch {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            container = try! ModelContainer(for: TranslationRecord.self, ChatConversation.self, configurations: config)
        }

        settings.loadSavedLanguages(into: appState)
        if let first = settings.activeEngines.first {
            appState.currentEngineType = first
        }

        SharedEnvironment.shared = SharedEnvironment(
            appState: appState,
            translationManager: manager,
            appSettings: settings,
            modelContainer: container
        )

        installMainMenu()

        statusBarController = StatusBarController()
    }

    /// Scope the SwiftData store under `~/Library/Application Support/<bundle ID>/`
    /// instead of the root of Application Support. The default ModelContainer
    /// init would drop a `default.store` straight into the shared root, where
    /// it sits indistinguishable from other non-sandboxed apps' files. Keying the
    /// folder on the bundle ID keeps release and development builds, and the
    /// original LingoBar, on separate history stores.
    private static func resolveStoreURL() -> URL {
        let fm = FileManager.default
        let base: URL
        if let appSupport = try? fm.url(for: .applicationSupportDirectory,
                                        in: .userDomainMask,
                                        appropriateFor: nil,
                                        create: true) {
            base = appSupport
        } else {
            base = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        }
        let folder = Bundle.main.bundleIdentifier ?? "com.baoxiaopai.LightAIBar"
        let dir = base.appendingPathComponent(folder, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("default.store")
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: String(localized: "Quit LightAIBar"),
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        let undo = editMenu.addItem(withTitle: "Undo",
                                    action: Selector(("undo:")),
                                    keyEquivalent: "z")
        undo.keyEquivalentModifierMask = [.command]
        let redo = editMenu.addItem(withTitle: "Redo",
                                    action: Selector(("redo:")),
                                    keyEquivalent: "Z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut",
                         action: #selector(NSText.cut(_:)),
                         keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy",
                         action: #selector(NSText.copy(_:)),
                         keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste",
                         action: #selector(NSText.paste(_:)),
                         keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All",
                         action: #selector(NSText.selectAll(_:)),
                         keyEquivalent: "a")
        editItem.submenu = editMenu

        NSApp.mainMenu = mainMenu
    }
}

@MainActor
final class SharedEnvironment {
    static var shared: SharedEnvironment!

    let appState: AppState
    let translationManager: TranslationManager
    let appSettings: AppSettings
    let modelContainer: ModelContainer

    init(
        appState: AppState,
        translationManager: TranslationManager,
        appSettings: AppSettings,
        modelContainer: ModelContainer
    ) {
        self.appState = appState
        self.translationManager = translationManager
        self.appSettings = appSettings
        self.modelContainer = modelContainer
    }
}
