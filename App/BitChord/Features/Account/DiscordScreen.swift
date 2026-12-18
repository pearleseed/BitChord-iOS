import BitChordCore
import Integrations
import SwiftUI

/// Discord Rich Presence (ports ui/screens/DiscordScreen.kt and DiscordDialogHost): the account it
/// posts as, what the card says, and a live preview of it.
///
/// The preview is the point of the screen. Every field here changes something about a card the
/// listener can't see from inside the app, so it draws the card as Discord will, from the track
/// actually playing, and updates as they change things.
///
/// Top to bottom, as on Android: the large "Discord" heading; the account card (tap to sign in when
/// not connected); "Enter a token instead" while not connected; the one-off warning about what a
/// token is; Rich presence (the master switch, lead with the song, audio quality, customise the
/// card); while customising, Presence (status, activity, name) and Buttons; the Preview; and
/// Disconnect while connected.
struct DiscordScreen: View {
    @Environment(AppSettings.self) var settings
    @Environment(PlayerController.self) var player
    @State private var alert: AccountAlert?
    @State private var showLogin = false

    /// Looks the connected account up; injectable so tests don't reach Discord.
    private let fetchUser: (String) async -> DiscordUserInfo?

    init(fetchUser: @escaping (String) async -> DiscordUserInfo? = DiscordTokenCheck.liveFetchUser) {
        self.fetchUser = fetchUser
    }

    var body: some View {
        @Bindable var settings = settings
        let connected = DiscordCard.connected(settings)
        let optionsEnabled = DiscordCard.presenceOptionsEnabled(settings)
        List {
            Section {
                DiscordAccountCard(onConnect: { showLogin = true })
                    .listRowInsets(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
            } header: {
                // The page's own large title (Android's displayLarge heading above the card).
                Text(tr(.discord))
                    .font(AppTheme.Typeface.display)
                    // `Color(.label)`, not `.primary`: a List section header resolves `.primary` to its own dimmed
                    // level.
                    .foregroundStyle(Color(.label))
                    .textCase(nil)
                    .accessibilityAddTraits(.isHeader)
                    .listRowInsets(EdgeInsets(top: 8, leading: 4, bottom: 14, trailing: 4))
            }

            if !connected {
                SettingsGroup(footer: tr(.discordSignInFooter)) {
                    SettingsRow(
                        symbol: "key.fill", title: tr(.enterTokenInstead),
                        subtitle: tr(.enterTokenInsteadSubtitle)
                    ) { present(.discordToken) }
                }
            }

            if !settings.discordInfoDismissed {
                DiscordNoticeCard(text: tr(.discordTokenWarning)) {
                    withAnimation { settings.discordInfoDismissed = true }
                }
            }

            SettingsGroup(header: tr(.richPresence), footer: tr(.discordPresenceFooter)) {
                SettingsToggleRow(
                    symbol: AppSymbol.discord, title: tr(.showWhatPlaying),
                    subtitle: connected ? nil : tr(.connectAccountFirst),
                    enabled: connected,
                    isOn: Binding(
                        get: { settings.discordRpcEnabled && connected },
                        set: { settings.discordRpcEnabled = $0 }))
                SettingsToggleRow(
                    symbol: "tag", title: tr(.leadWithSong), subtitle: tr(.leadWithSongSubtitle),
                    enabled: optionsEnabled, isOn: $settings.discordUseDetails)
                SettingsToggleRow(
                    symbol: "waveform", title: tr(.discordShowAudioQuality),
                    subtitle: tr(.discordShowAudioQualitySubtitle),
                    enabled: optionsEnabled, isOn: $settings.discordShowAudioQuality)
                SettingsToggleRow(
                    symbol: "slider.horizontal.3", title: tr(.customizeCard),
                    subtitle: tr(.customizeCardSubtitle),
                    enabled: optionsEnabled, isOn: $settings.discordAdvancedMode)
            }

            if DiscordCard.showsCustomization(settings) {
                SettingsGroup(header: tr(.presence)) {
                    SettingsRow(
                        symbol: "record.circle", title: tr(.status),
                        value: DiscordPresenceStatus(stored: settings.discordStatus).label
                    ) { present(.discordStatus) }
                    SettingsRow(
                        symbol: "slider.horizontal.3", title: tr(.activity),
                        value: DiscordActivityKind(stored: settings.discordActivityType).label
                    ) { present(.discordActivityType) }
                    SettingsRow(
                        symbol: "tag", title: tr(.name),
                        subtitle: settings.discordActivityName.isEmpty
                            ? DiscordCard.appName : settings.discordActivityName
                    ) {
                        present(.discordActivityName)
                    }
                }
                SettingsGroup(header: tr(.buttons), footer: tr(.discordButtonsFooter)) {
                    AccountSwitchRow(
                        symbol: "button.horizontal", title: tr(.firstButton),
                        subtitle: settings.discordButton1Text.isEmpty
                            ? DiscordPresenceClient.defaultButton1 : settings.discordButton1Text,
                        isOn: $settings.discordButton1Visible
                    ) { present(.discordButton1) }
                    AccountSwitchRow(
                        symbol: "button.horizontal", title: tr(.secondButton),
                        subtitle: settings.discordButton2Text.isEmpty
                            ? DiscordPresenceClient.defaultButton2 : settings.discordButton2Text,
                        isOn: $settings.discordButton2Visible
                    ) { present(.discordButton2) }
                }
            }

            SettingsGroup(header: tr(.preview), footer: player.currentSong == nil ? tr(.playToPreview) : nil) {
                RichPresencePreview()
                    .listRowInsets(EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16))
            }

            if connected {
                SettingsGroup {
                    SettingsCenteredActionRow(label: tr(.disconnect)) { settings.clearDiscordAccount() }
                }
            }
        }
        .settingsGroupList()
        .adaptiveScrollEdgeEffect(.top)
        .contentMargins(.bottom, 24, for: .scrollContent)
        .navigationTitle(tr(.discord))
        .navigationBarTitleDisplayMode(.inline)
        // Refreshes the cached profile whenever the connected account changes. A failure leaves
        // the cache standing: the usual reason for one is being offline, and blanking the name every
        // time the phone loses signal would read as having been signed out.
        .task(id: settings.discordToken) {
            let token = settings.discordToken
            if token.isEmpty {
                settings.setDiscordAccount(username: "", name: "", avatar: nil)
                return
            }
            if let info = await fetchUser(token), token == settings.discordToken {
                settings.setDiscordAccount(username: info.username, name: info.name, avatar: info.avatar)
            }
        }
        .sheet(isPresented: $showLogin) {
            DiscordLoginScreen()
        }
        .accountAlert($alert) { which in
            alertView(which)
        }
        #if DEBUG
            .onAppear {
                if AccountDebugLaunch.takeAlert(.discordToken) != nil { present(.discordToken) }
                if AccountDebugLaunch.takeAlert(.discordStatus) != nil { present(.discordStatus) }
                if AccountDebugLaunch.take(.discordLogin) != nil { showLogin = true }
            }
        #endif
    }

    @ViewBuilder
    private func alertView(_ which: AccountAlert) -> some View {
        switch which {
        case .discordStatus:
            ChoiceAlert(
                title: tr(.status), message: tr(.statusDialogMessage),
                options: DiscordPresenceStatus.allCases,
                selected: DiscordPresenceStatus(stored: settings.discordStatus),
                label: \.label, detail: { $0.detail },
                onSelect: { settings.discordStatus = $0.rawValue }, onDismiss: closeAlert)
        case .discordActivityType:
            let name = settings.discordActivityName.isEmpty ? DiscordCard.appName : settings.discordActivityName
            ChoiceAlert(
                title: tr(.activity), message: tr(.activityDialogMessage),
                options: DiscordActivityKind.allCases,
                selected: DiscordActivityKind(stored: settings.discordActivityType),
                label: \.label, detail: { "\u{201C}\($0.verb) \(name)\u{201D}" },
                onSelect: { settings.discordActivityType = $0.rawValue }, onDismiss: closeAlert)
        case .discordActivityName:
            TextValueAlert(
                title: tr(.name), message: tr(.activityNameMessage(DiscordCard.appName)),
                placeholder: DiscordCard.appName, initial: settings.discordActivityName,
                onSave: { settings.discordActivityName = $0 }, onDismiss: closeAlert)
        case .discordButton1:
            TextValueAlert(
                title: tr(.firstButton), message: tr(.discordButtonVariables),
                placeholder: DiscordPresenceClient.defaultButton1, initial: settings.discordButton1Text,
                onSave: { settings.discordButton1Text = $0 }, onDismiss: closeAlert)
        case .discordButton2:
            TextValueAlert(
                title: tr(.secondButton), message: tr(.discordButtonVariables),
                placeholder: DiscordPresenceClient.defaultButton2, initial: settings.discordButton2Text,
                onSave: { settings.discordButton2Text = $0 }, onDismiss: closeAlert)
        default:
            DiscordTokenAlert(onDismiss: closeAlert, fetchUser: fetchUser)
        }
    }

    private func present(_ which: AccountAlert) {
        setAccountAlert($alert, which)
    }

    private func closeAlert() {
        setAccountAlert($alert, nil)
    }
}

/// Who this posts as. Same frame as the account card, with Discord's status dot on the photo.
private struct DiscordAccountCard: View {
    let onConnect: () -> Void
    @Environment(AppSettings.self) var settings

    var body: some View {
        let connected = DiscordCard.connected(settings)
        let content = HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                AccountAvatar(
                    url: settings.discordAvatar.isEmpty ? nil : settings.discordAvatar, size: 52,
                    placeholderSymbol: AppSymbol.discord)
                if connected {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 10, height: 10)
                        // Ringed in the card's own colour so it reads as punched out of the photo.
                        .padding(2.5)
                        .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
                        .offset(x: 1, y: 1)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(DiscordCard.accountTitle(settings))
                    .font(AppTheme.Typeface.titleLarge)
                    .lineLimit(1)
                Text(DiscordCard.accountSubtitle(settings))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !connected { SettingsChevron() }
        }
        .contentShape(Rectangle())

        if connected {
            content
                .accessibilityElement(children: .combine)
                .accessibilityValue(DiscordPresenceStatus(stored: settings.discordStatus).label)
        } else {
            Button(action: onConnect) { content }
                .buttonStyle(SettingsRowButtonStyle())
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("discord.card")
        }
    }

    /// Android paints primary / tertiary / error. This app's accent is red, which would make
    /// "online" read as do-not-disturb, so the dots take the colours the status alert describes
    /// ("Green dot", "Amber crescent", "Red dash").
    private var statusColor: Color {
        switch DiscordPresenceStatus(stored: settings.discordStatus) {
        case .online: return .green
        case .idle: return .orange
        case .dnd: return .red
        }
    }
}

/// A one-off explanation with its own dismiss, shaped like a settings group.
private struct DiscordNoticeCard: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        Section {
            VStack(alignment: .trailing, spacing: 0) {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Button(tr(.gotIt), action: onDismiss)
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
            }
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 4, trailing: 8))
        } header: {
            Color.clear.frame(height: 0)
                .listRowInsets(EdgeInsets(top: 26, leading: 0, bottom: 0, trailing: 0))
        }
    }
}
