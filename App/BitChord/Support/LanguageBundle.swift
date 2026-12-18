import Foundation
import SwiftUI

/// Overrides the lookup locale for an in-app language change without relaunching.
///
/// The app runs in whichever language was chosen here, and restarts reset nothing: every read goes
/// through ``localized(_:)`` / ``tr(_:)`` against ``locale`` rather than baking the system locale in
/// at startup.
enum LanguageBundle {
    static let preferenceKey = "app_language"
    private static let defaultCode = "en"
    /// Stored when no language has been picked (Android's `SYSTEM_DEFAULT`), or as an invalid pick.
    static let systemCode = "system"

    /// The languages the app ships a localization for, in the picker's order.
    static let supported: [String] = [
        "en", "de", "es", "fr", "he", "hi", "id", "it",
        "ja", "pl", "pt", "ru", "th", "tr", "vi", "zh-Hans"
    ]

    /// The active override tag, or `nil` when following the device language.
    static var override: String? {
        get { resolvedOverride() }
        set {
            guard let code = newValue, supported.contains(code) else {
                UserDefaults.standard.removeObject(forKey: preferenceKey)
                return
            }
            UserDefaults.standard.set(code, forKey: preferenceKey)
        }
    }

    static var current: Bundle {
        guard let code = override,
            let path = Bundle.main.path(forResource: code, ofType: "lproj"),
            let bundle = Bundle(path: path)
        else { return .main }
        return bundle
    }

    static var locale: Locale {
        if let code = override { return Locale(identifier: code) }
        return .current
    }

    static func percent(_ wholePercent: Int) -> String {
        wholePercent.formatted(.percent.locale(locale))
    }

    static var layoutDirection: LayoutDirection {
        layoutDirection(override: override, preferred: Locale.preferredLanguages)
    }

    static func layoutDirection(override: String?, preferred: [String]) -> LayoutDirection {
        // Explicit app override: only use that language's writing direction.
        if let override {
            let dir = Locale.Language(identifier: override).characterDirection
            return dir == .rightToLeft ? .rightToLeft : .leftToRight
        }
        // System default: follow the first preferred language that bitChord actually localizes
        // into. If none matches (e.g. Arabic where bitChord falls back to English), UI stays LTR.
        for tag in preferred where supportedTag(for: tag) != nil {
            let dir = Locale.Language(identifier: tag).characterDirection
            return dir == .rightToLeft ? .rightToLeft : .leftToRight
        }
        return .leftToRight
    }

    /// Resolves a generated `LocalizedStringResource` using the active in-app language override.
    static func localized(_ resource: LocalizedStringResource) -> String {
        var localized = resource
        localized.locale = locale
        return String(localized: localized)
    }

    private static func supportedTag(for identifier: String) -> String? {
        let lower = identifier.lowercased()
        if let exact = supported.first(where: { $0.lowercased() == lower }) { return exact }
        if lower.hasPrefix("zh") {
            return supported.contains("zh-Hans") ? "zh-Hans" : nil
        }
        let lang = Locale.Language(identifier: identifier).languageCode?.identifier.lowercased()
        return supported.first { $0.lowercased() == lang }
    }

    private static func resolvedOverride() -> String? {
        guard let stored = UserDefaults.standard.string(forKey: preferenceKey),
            supported.contains(stored)
        else { return nil }
        return stored
    }

    /// Resets cached state for unit tests.
    static func invalidate() {}
}

/// Resolves a String Catalog resource respecting the active in-app language selection.
func tr(_ resource: LocalizedStringResource) -> String {
    LanguageBundle.localized(resource)
}
