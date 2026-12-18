import BitChordCore
import SwiftUI

// Ports ui/screens/SpotifyCanvasAuthScreen.kt, opened from Settings › Appearance › "Set up Spotify
// Canvas" (under Animated cover art).

/// The sp_dc cookie Spotify Canvas needs, plus the two Canvas behaviour switches. Save stores the
/// token and goes back, as Android's does.
struct SpotifyCanvasSetupScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var tokenInput = ""
    @State private var loaded = false

    var body: some View {
        @Bindable var settings = settings
        List {
            Section {
                Text(tr(.spotifyCanvasSetupDescription))
                    .font(.body)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
            }
            Section {
                SettingsToggleRow(
                    title: tr(.disableSpotifyCanvas), isOn: $settings.disableSpotifyCanvas)
                SettingsToggleRow(
                    title: tr(.spotifyCanvasAutoHide), subtitle: tr(.spotifyCanvasAutoHideSubtitle),
                    enabled: !settings.disableSpotifyCanvas, isOn: $settings.spotifyCanvasAutoHide)
                SettingsToggleRow(
                    title: tr(.prioritizeSpotifyCanvas), subtitle: tr(.prioritizeSpotifyCanvasSubtitle),
                    enabled: !settings.disableSpotifyCanvas, isOn: $settings.prioritizeSpotifyCanvas)
            } footer: {
                Text(tr(.spotifyCanvasSetupSteps))
            }
            Section {
                SecureField(tr(.spdcToken), text: $tokenInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.password)
                    .accessibilityIdentifier("spotifyCanvas.token")
            } header: {
                Text(tr(.spdcToken))
            }
            Section {
                Button {
                    settings.spotifySpdcToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    dismiss()
                } label: {
                    Text(tr(.save))
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .listStyle(.insetGrouped)
        .adaptiveScrollEdgeEffect(.top)
        .navigationTitle(tr(.spotifyCanvasSetup))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            tokenInput = settings.spotifySpdcToken
        }
    }
}
