import AppKit

@main
struct LightAIBarApp {
    static func main() {
        alignInterfaceLanguageWithSystem()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }

    /// Per SPEC §四: every Chinese variant → zh-Hans, everything else → en. We avoid writing
    /// `AppleLanguages` to UserDefaults.standard (it'd freeze the per-app override across launches);
    /// instead probe the global `.GlobalPreferences` domain, then only pin zh-Hans for zh-Hant
    /// variants (Bundle's {en, zh-Hans} match won't fold Traditional → Simplified on its own).
    private static func alignInterfaceLanguageWithSystem() {
        let systemFirst = systemPreferredLanguage().lowercased()
        let isTraditional = systemFirst.hasPrefix("zh") && (
            systemFirst.contains("hant")
                || systemFirst.hasSuffix("-tw")
                || systemFirst.hasSuffix("-hk")
                || systemFirst.hasSuffix("-mo")
        )
        if isTraditional {
            UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
    }

    /// Bypasses our own per-app `AppleLanguages` override and reads the global system preference.
    private static func systemPreferredLanguage() -> String {
        let value = CFPreferencesCopyAppValue(
            "AppleLanguages" as CFString,
            kCFPreferencesAnyApplication
        ) as? [String]
        return value?.first ?? "en"
    }
}
