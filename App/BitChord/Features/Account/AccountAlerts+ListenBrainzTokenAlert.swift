import BitChordCore
import Integrations
import SwiftUI

// MARK: - The alerts

/// ListenBrainz token entry (Android `ListenBrainzTokenAlert`): Save stores the trimmed token.
struct ListenBrainzTokenAlert: View {
    let onDismiss: () -> Void
    @Environment(AppSettings.self) var settings
    @State var token = ""

    var body: some View {
        FrostedAlertCard(onDismiss: onDismiss) {
            AlertBody {
                AlertHeader(title: tr(.listenbrainzToken), message: tr(.listenbrainzTokenDescription))
                    .padding(.bottom, 14)
                AlertTextField(placeholder: tr(.apiToken), text: $token, onSubmit: save)
            }
            AlertRule()
            AlertAction(label: tr(.save), emphasised: true, action: save)
            AlertRule()
            AlertAction(label: tr(.cancel), action: onDismiss)
        }
        .onAppear { token = settings.listenBrainzToken }
    }

    private func save() {
        settings.listenBrainzToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        onDismiss()
    }
}

/// Last.fm username and password (Android `LastfmLoginAlert` and its host in MainActivity): the
/// sign-in runs with the card open, "Signing in…" on the button, and a failure replaces the message
/// in red.
struct LastfmLoginAlert: View {
    let onDismiss: () -> Void
    /// Exchanges the credentials for a session; injectable so tests don't reach Last.fm.
    var signIn: (String, String) async throws -> LastFMSessionInfo

    @Environment(AppSettings.self) var settings
    @State private var username = ""
    @State private var password = ""
    @State var error: String?
    @State private var loading = false
    @FocusState private var focus: Field?

    private enum Field { case username, password }

    var body: some View {
        let canSubmit = !loading && !username.isBlankText && !password.isBlankText
        FrostedAlertCard(dismissible: !loading, onDismiss: onDismiss) {
            AlertBody {
                AlertHeader(
                    title: tr(.lastfmLogin), message: error ?? tr(.lastfmLoginDescription), isError: error != nil
                )
                .padding(.bottom, 14)
                AlertTextField(
                    placeholder: tr(.username), text: $username, enabled: !loading,
                    contentType: .username, submitLabel: .next
                ) { focus = .password }
                .focused($focus, equals: .username)
                AlertTextField(
                    placeholder: tr(.password), text: $password, isSecure: true, enabled: !loading,
                    contentType: .password
                ) { if canSubmit { submit() } }
                .focused($focus, equals: .password)
                .padding(.top, 8)
            }
            AlertRule()
            AlertAction(
                label: loading ? tr(.signingIn) : tr(.signIn), emphasised: true, enabled: canSubmit, action: submit)
            AlertRule()
            AlertAction(label: tr(.cancel), enabled: !loading, action: onDismiss)
        }
    }

    private func submit() {
        loading = true
        error = nil
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        Task {
            do {
                let session = try await signIn(name, secret)
                AccountScrobbling.didSignInToLastfm(session, settings: settings)
                loading = false
                onDismiss()
            } catch {
                self.error = AccountScrobbling.loginErrorMessage(error)
                loading = false
            }
        }
    }
}

/// Manual Discord token entry (Android `DiscordTokenAlert` hosted by `DiscordDialogHost`): the
/// token is verified with Discord before it is saved, because one that doesn't work fails silently
/// later — the presence simply never appears.
struct DiscordTokenAlert: View {
    let onDismiss: () -> Void
    var fetchUser: (String) async -> DiscordUserInfo?

    @Environment(AppSettings.self) var settings
    @State var token = ""
    @State var error: String?
    @State private var checking = false

    var body: some View {
        let canSave = !checking && !token.isBlankText
        FrostedAlertCard(dismissible: !checking, onDismiss: onDismiss) {
            AlertBody {
                AlertHeader(
                    title: tr(.discordToken), message: error ?? tr(.discordTokenDescription), isError: error != nil
                )
                .padding(.bottom, 14)
                AlertTextField(placeholder: tr(.token), text: $token, isSecure: true, enabled: !checking) {
                    if canSave { save() }
                }
            }
            AlertRule()
            AlertAction(label: checking ? tr(.checking) : tr(.save), emphasised: true, enabled: canSave, action: save)
            AlertRule()
            AlertAction(label: tr(.cancel), enabled: !checking, action: onDismiss)
        }
    }

    private func save() {
        checking = true
        error = nil
        Task {
            if await DiscordTokenCheck.verifyAndSave(token, settings: settings, fetchUser: fetchUser) {
                onDismiss()
            } else {
                error = tr(.discordTokenRejected)
                checking = false
            }
        }
    }
}

/// A pasted Discord token, checked with Discord before anything is stored.
@MainActor
enum DiscordTokenCheck {
    nonisolated static let liveFetchUser: @Sendable (String) async -> DiscordUserInfo? = { token in
        await DiscordAccountService.fetchUserInfo(session: BitChordHTTP.session, token: token)
    }

    /// Stores the trimmed token and who it belongs to if Discord accepts it; returns whether it did.
    static func verifyAndSave(
        _ token: String, settings: AppSettings,
        fetchUser: (String) async -> DiscordUserInfo?
    ) async -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let info = await fetchUser(trimmed) else { return false }
        settings.setDiscordAccount(username: info.username, name: info.name, avatar: info.avatar)
        settings.discordToken = trimmed
        return true
    }
}

/// One free-text presence field (Android `TextValueAlert`): an activity name or a button label.
struct TextValueAlert: View {
    let title: String
    let message: String
    let placeholder: String
    let initial: String
    let onSave: (String) -> Void
    let onDismiss: () -> Void

    @State var value = ""

    var body: some View {
        FrostedAlertCard(onDismiss: onDismiss) {
            AlertBody {
                AlertHeader(title: title, message: message)
                    .padding(.bottom, 14)
                AlertTextField(placeholder: placeholder, text: $value) { save() }
            }
            AlertRule()
            AlertAction(label: tr(.save), emphasised: true, action: save)
            AlertRule()
            AlertAction(label: tr(.cancel), action: onDismiss)
        }
        .onAppear { value = initial }
    }

    private func save() {
        onSave(value.trimmingCharacters(in: .whitespacesAndNewlines))
        onDismiss()
    }
}

/// A single choice that commits on tap (Android `ChoiceAlert`); Cancel is the only action.
struct ChoiceAlert<Option: Hashable>: View {
    let title: String
    var message: String?
    let options: [Option]
    let selected: Option
    let label: (Option) -> String
    var detail: (Option) -> String? = { _ in nil }
    let onSelect: (Option) -> Void
    let onDismiss: () -> Void

    var body: some View {
        FrostedAlertCard(onDismiss: onDismiss) {
            AlertBody {
                AlertHeader(title: title, message: message)
            }
            ForEach(options, id: \.self) { option in
                AlertRule()
                AlertChoiceRow(label: label(option), detail: detail(option), checked: option == selected) {
                    Haptics.shared.play(.tick)
                    onSelect(option)
                    onDismiss()
                }
            }
            AlertRule()
            AlertAction(label: tr(.cancel), action: onDismiss)
        }
    }
}

extension String {
    /// Empty or only whitespace (Kotlin's `isBlank`).
    fileprivate var isBlankText: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}
