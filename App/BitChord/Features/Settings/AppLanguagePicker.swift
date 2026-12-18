import Foundation
import SwiftUI

// Ports ui/components/AppLanguageDialog.kt: the in-app language list.

/// One language the app ships: its `.lproj` identifier and its name in the current language.
struct AppLanguage: Hashable, Identifiable, Sendable {
    /// The localization identifier (`LanguageBundle.supported`), e.g. "he", "zh-Hans".
    let code: String
    let name: @Sendable () -> String
    var id: String { code }

    static func == (lhs: AppLanguage, rhs: AppLanguage) -> Bool { lhs.code == rhs.code }
    func hash(into hasher: inout Hasher) { hasher.combine(code) }

    /// Android's `SUPPORTED_LANGUAGES`, in its order. Android's "zh" is the Simplified Chinese
    /// catalog, `zh-Hans` on iOS.
    static let all: [AppLanguage] = [
        AppLanguage(code: "en", name: { tr(.english) }),
        AppLanguage(code: "es", name: { tr(.spanish) }),
        AppLanguage(code: "fr", name: { tr(.french) }),
        AppLanguage(code: "de", name: { tr(.german) }),
        AppLanguage(code: "pl", name: { tr(.polish) }),
        AppLanguage(code: "pt", name: { tr(.portuguese) }),
        AppLanguage(code: "id", name: { tr(.indonesian) }),
        AppLanguage(code: "hi", name: { tr(.hindi) }),
        AppLanguage(code: "ja", name: { tr(.japanese) }),
        AppLanguage(code: "ru", name: { tr(.russian) }),
        AppLanguage(code: "zh-Hans", name: { tr(.chinese) }),
        AppLanguage(code: "he", name: { tr(.hebrew) }),
        AppLanguage(code: "it", name: { tr(.italian) }),
        AppLanguage(code: "tr", name: { tr(.turkish) }),
        AppLanguage(code: "th", name: { tr(.thai) }),
        AppLanguage(code: "vi", name: { tr(.vietnamese) })
    ]

    /// The language the UI is in now: the in-app choice, else the first of the system's preferred
    /// languages the app ships, else English (Android `languageDisplayNameRes`'s fallback).
    static func current(
        override: String? = LanguageBundle.override,
        preferred: [String] = Locale.preferredLanguages
    ) -> AppLanguage {
        if let override, let match = all.first(where: { $0.code == override }) { return match }
        for identifier in preferred {
            if let match = match(identifier) { return match }
        }
        return all[0]
    }

    /// The shipped language a BCP-47 identifier ("pt-BR", "zh-Hans-CN", "he-IL") falls under.
    static func match(_ identifier: String) -> AppLanguage? {
        let language = Locale.Language(identifier: identifier)
        guard let code = language.languageCode?.identifier else { return nil }
        if code == "zh" {
            // Only the Simplified catalog ships; Traditional Chinese falls through to English
            // rather than being shown the wrong script.
            let script = language.script?.identifier
            let region = language.region?.identifier
            let traditional = script == "Hant" || (script == nil && ["TW", "HK", "MO"].contains(region ?? ""))
            return traditional ? nil : all.first { $0.code == "zh-Hans" }
        }
        return all.first { $0.code == code }
    }
}

/// The picker: title and description, then one row per language with a tick on the current one.
/// Tapping a row applies it and closes, rather than waiting on a separate Done action.
///
/// Android drew this as a frosted centred alert; a list this long doesn't fit an iOS alert, so it
/// is a sheet, the closest native control.
struct AppLanguagePicker: View {
    let selected: AppLanguage
    let onSelect: (AppLanguage) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(AppLanguage.all) { language in
                        Button {
                            Haptics.shared.play(.select)
                            dismiss()
                            onSelect(language)
                        } label: {
                            HStack {
                                Text(language.name())
                                    .foregroundStyle(.primary)
                                Spacer()
                                if language == selected {
                                    Image(systemName: "checkmark")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(Color.accentColor)
                                        .accessibilityHidden(true)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(SettingsRowButtonStyle())
                        .accessibilityAddTraits(language == selected ? .isSelected : [])
                    }
                } header: {
                    Text(tr(.appLanguageDescription))
                        .textCase(nil)
                        .font(.footnote)
                }
            }
            .adaptiveScrollEdgeEffect(.top)
            .navigationTitle(tr(.appLanguage))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(.cancel)) { dismiss() }
                }
            }
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
