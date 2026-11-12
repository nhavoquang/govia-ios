import Foundation

/// GoVia speaks Vietnamese and English. The app follows the iPhone's language
/// (or the per-app language in iOS Settings > GoVia > Language): Vietnamese if chosen, English otherwise.
enum L10n {
    /// Overridable in tests.
    static var vietnamese: Bool = {
        let lang = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "en"
        return lang.hasPrefix("vi")
    }()
}

/// The text in the current language: `L("Gửi lên đồng hồ", "Send to watch")`.
func L(_ vi: String, _ en: String) -> String {
    L10n.vietnamese ? vi : en
}
