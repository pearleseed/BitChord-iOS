import BitChordCore
import SwiftUI

/// Validation and persistence state for the artist signature API editor.
struct SignatureApiEditorState: Equatable {
    var enabled: Bool
    var urlText: String

    @MainActor
    init(settings: AppSettings) {
        enabled = settings.artistSignatureEnabled
        urlText = settings.artistSignatureApiUrl
    }

    var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var validationError: String? {
        if enabled {
            return ArtistHeaderChoice.validatedEndpointURL(trimmedURL) == nil
                ? tr(.artistSignatureInvalidUrl)
                : nil
        }
        if !trimmedURL.isEmpty && ArtistHeaderChoice.validatedEndpointURL(trimmedURL) == nil {
            return tr(.artistSignatureInvalidUrl)
        }
        return nil
    }

    var canSave: Bool {
        validationError == nil
    }

    @MainActor
    @discardableResult
    func save(to settings: AppSettings) -> Bool {
        guard canSave else { return false }
        settings.artistSignatureEnabled = enabled
        settings.artistSignatureApiUrl = trimmedURL
        return true
    }

    @MainActor
    mutating func clear(in settings: AppSettings) {
        enabled = false
        urlText = ""
        settings.artistSignatureEnabled = false
        settings.artistSignatureApiUrl = ""
    }
}

/// Configures the opt-in HTTPS endpoint used to fetch artist signature artwork when no catalogue
/// title logo is available (ports `ui/screens/SignatureApiEditor.kt`).
struct SignatureApiEditorSheet: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var editor = SignatureApiEditorState(enabled: false, urlText: "")
    @State private var loaded = false

    private var canClear: Bool {
        editor.enabled || !editor.trimmedURL.isEmpty
            || settings.artistSignatureEnabled || !settings.artistSignatureApiUrl.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SettingsToggleRow(
                        title: tr(.artistSignatureEnable),
                        subtitle: tr(.artistSignatureEnableSubtitle),
                        isOn: $editor.enabled
                    )
                    .accessibilityIdentifier("signatureEditor.toggle")
                }

                Section {
                    TextField(tr(.artistSignatureApiPlaceholder), text: $editor.urlText)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit { saveAndDismiss() }
                        .accessibilityIdentifier("signatureEditor.url")
                } header: {
                    Text(tr(.artistSignatureApiUrl))
                } footer: {
                    if let error = editor.validationError {
                        Text(error)
                            .foregroundStyle(.red)
                    } else {
                        Text(tr(.artistSignatureApiFooter))
                    }
                }

                if canClear {
                    Section {
                        Button(tr(.artistSignatureClear), role: .destructive) {
                            editor.clear(in: settings)
                            dismiss()
                        }
                        .accessibilityIdentifier("signatureEditor.clear")
                    }
                }
            }
            .adaptiveScrollEdgeEffect(.top)
            .navigationTitle(tr(.artistSignature))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr(.cancel)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr(.save)) { saveAndDismiss() }
                        .disabled(!editor.canSave)
                        .accessibilityIdentifier("signatureEditor.save")
                }
            }
            .onAppear {
                guard !loaded else { return }
                loaded = true
                editor = SignatureApiEditorState(settings: settings)
            }
        }
        .adaptiveSheetBackground()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func saveAndDismiss() {
        guard editor.save(to: settings) else { return }
        dismiss()
    }
}

extension SignatureApiEditorState {
    fileprivate init(enabled: Bool, urlText: String) {
        self.enabled = enabled
        self.urlText = urlText
    }
}
