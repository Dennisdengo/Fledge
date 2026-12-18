import Foundation

// MARK: - Global language (中文 / English, instantly switchable)

/// User-facing language preference stored in settings.
enum AppLanguage: String, Codable, CaseIterable, Identifiable {
    case system, zh, en

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L("跟随系统", "System")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

enum ResolvedLang: String {
    case zh, en
}

/// Tiny runtime localizer. Every visible string goes through `L(zh, en)`;
/// switching the language only flips `Loc.lang` and republishes settings, so
/// SwiftUI re-evaluates every view with the new language immediately.
enum Loc {
    static var lang: ResolvedLang = .zh

    static var isEnglish: Bool { lang == .en }

    static func resolve(_ setting: AppLanguage) -> ResolvedLang {
        switch setting {
        case .zh: return .zh
        case .en: return .en
        case .system:
            let first = Locale.preferredLanguages.first ?? "zh-Hans"
            if first.hasPrefix("zh") { return .zh }
            return .en
        }
    }

    static func apply(_ setting: AppLanguage) {
        lang = resolve(setting)
    }

    /// Product name in the current interface language.
    static var brand: String { L("初羽", "Fledge") }
}

/// Pick the string for the active interface language.
func L(_ zh: String, _ en: String) -> String {
    Loc.lang == .zh ? zh : en
}

/// A bilingual literal used by static catalogs (providers, models) that are
/// built once and read later: `.text` resolves at access time, so switching
/// language updates the catalog without rebuilding it.
struct Bi: Hashable, Codable {
    let zh: String
    let en: String

    init(_ zh: String, _ en: String) {
        self.zh = zh
        self.en = en
    }

    var text: String { L(zh, en) }
}
