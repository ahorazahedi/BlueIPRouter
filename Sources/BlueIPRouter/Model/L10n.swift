import BlueIPRouterCore
import Foundation

enum L10n {
    private static let resourceBundle: Bundle = {
        let name = "BlueIPRouter_BlueIPRouter.bundle"
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent(name),
           let b = Bundle(url: resURL) {
            return b
        }
        let mainPath = Bundle.main.bundleURL.appendingPathComponent(name)
        if let b = Bundle(url: mainPath) {
            return b
        }
        if let resURL = Bundle.main.resourceURL,
           FileManager.default.fileExists(atPath: resURL.appendingPathComponent("en.lproj").path) {
            return Bundle.main
        }
        return Bundle.module
    }()

    private static func bundle(for code: String) -> Bundle {
        if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        if let path = resourceBundle.path(forResource: code, ofType: "lproj"),
           let b = Bundle(path: path) {
            return b
        }
        return resourceBundle
    }

    static func tr(_ key: String, _ args: CVarArg...) -> String {
        let b = bundle(for: AppLanguage.effectiveCode)
        let template = b.localizedString(forKey: key, value: key, table: nil)
        guard !args.isEmpty else { return template }
        return String(format: template, locale: AppLanguage.effectiveLocale, arguments: args)
    }

    /// Noun forms per language as [one, few, many]. English, German and French only use one/other.
    private struct Noun {
        let en: (String, String)
        let ru: (String, String, String)
        let de: (String, String)
        let fr: (String, String)
    }

    private static func plural(_ count: Int, _ noun: Noun) -> String {
        switch AppLanguage.effectiveCode {
        case "ru":
            // Russian has three plural forms; pick the one matching the count.
            let n = abs(count) % 100
            let n1 = n % 10
            if n > 10 && n < 20 { return "\(count) \(noun.ru.2)" }
            if n1 == 1 { return "\(count) \(noun.ru.0)" }
            if n1 >= 2 && n1 <= 4 { return "\(count) \(noun.ru.1)" }
            return "\(count) \(noun.ru.2)"
        case "de":
            return "\(count) \(abs(count) == 1 ? noun.de.0 : noun.de.1)"
        case "fr":
            // French treats 0 and 1 as singular.
            return "\(count) \(abs(count) <= 1 ? noun.fr.0 : noun.fr.1)"
        default:
            return "\(count) \(abs(count) == 1 ? noun.en.0 : noun.en.1)"
        }
    }

    static func pluralRule(_ count: Int) -> String {
        plural(count, Noun(en: ("rule", "rules"), ru: ("правило", "правила", "правил"),
                           de: ("Regel", "Regeln"), fr: ("règle", "règles")))
    }

    static func pluralChange(_ count: Int) -> String {
        plural(count, Noun(en: ("change", "changes"), ru: ("изменение", "изменения", "изменений"),
                           de: ("Änderung", "Änderungen"), fr: ("modification", "modifications")))
    }

    static func pluralRoute(_ count: Int) -> String {
        plural(count, Noun(en: ("route", "routes"), ru: ("маршрут", "маршрута", "маршрутов"),
                           de: ("Route", "Routen"), fr: ("route", "routes")))
    }

    static func pluralRange(_ count: Int) -> String {
        plural(count, Noun(en: ("range", "ranges"), ru: ("диапазон", "диапазона", "диапазонов"),
                           de: ("Bereich", "Bereiche"), fr: ("plage", "plages")))
    }
}
