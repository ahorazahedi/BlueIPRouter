import Foundation

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, en, ru, de, fr

    public static let defaultsKey = "bir.language"

    /// Language codes the app ships translations for.
    public static let supportedCodes = ["en", "ru", "de", "fr"]

    public var id: String { rawValue }

    public static var stored: AppLanguage {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let val = AppLanguage(rawValue: raw) else { return .system }
            return val
        }
        set {
            if newValue == .system {
                UserDefaults.standard.removeObject(forKey: defaultsKey)
            } else {
                UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            }
        }
    }

    /// The language in use: the stored choice, or the first supported language of the system's preferred list.
    public static var effectiveCode: String {
        let chosen = stored
        if chosen != .system { return chosen.rawValue }
        for preferred in Locale.preferredLanguages {
            let code = preferred.lowercased()
            if let match = supportedCodes.first(where: { code == $0 || code.hasPrefix($0 + "-") }) { return match }
        }
        return "en"
    }

    /// Locale used to format numbers inside translated strings.
    public static var effectiveLocale: Locale {
        switch effectiveCode {
        case "ru": return Locale(identifier: "ru_RU")
        case "de": return Locale(identifier: "de_DE")
        case "fr": return Locale(identifier: "fr_FR")
        default: return Locale(identifier: "en_US")
        }
    }
}

/// Lightweight localization helper for BlueIPRouterCore. The helper binary has no resource bundle, so the
/// translations are compiled in (see CoreStrings). The English text is the key and the fallback.
public enum CoreL10n {
    public static func tr(_ en: String, _ args: CVarArg...) -> String {
        let code = AppLanguage.effectiveCode
        let fmt = CoreStrings.table(for: code)?[en] ?? en
        guard !args.isEmpty else { return fmt }
        return String(format: fmt, locale: AppLanguage.effectiveLocale, arguments: args)
    }
}
