import Foundation

/// GoVia speaks Vietnamese and English. The user picks the language in Cài đặt > Ngôn ngữ
/// ("system" follows the iPhone / per-app language: Vietnamese if chosen, English otherwise).
enum L10n {
    /// UserDefaults key: "system", "vi" or "en".
    static let key = "appLanguage"

    /// Set by tests to pin the language.
    static var override: Bool?

    static let systemIsVietnamese: Bool = {
        let lang = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
        return lang.hasPrefix("vi")
    }()

    static var vietnamese: Bool {
        get {
            if let override { return override }
            switch UserDefaults.standard.string(forKey: key) {
            case "vi": return true
            case "en": return false
            default: return systemIsVietnamese
            }
        }
        set { override = newValue }
    }

    /// "vi" or "en": the language in use right now (also sent to the watch).
    static var code: String { vietnamese ? "vi" : "en" }
}

/// The text in the current language: `L("Gửi lên đồng hồ", "Send to watch")`.
func L(_ vi: String, _ en: String) -> String {
    L10n.vietnamese ? vi : en
}
