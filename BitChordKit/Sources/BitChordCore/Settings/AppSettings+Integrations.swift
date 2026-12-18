import Foundation

extension AppSettings {
    // MARK: Scrobbling

    public var lastfmEnabled: Bool {
        get { integrations.lastfmEnabled }
        set { integrations.lastfmEnabled = newValue }
    }
    public var lastfmUsername: String {
        get { integrations.lastfmUsername }
        set { integrations.lastfmUsername = newValue }
    }
    public var lastfmSessionKey: String {
        get { readCredential(.lastfmSessionKey) }
        set { writeCredential(.lastfmSessionKey, newValue) }
    }
    public var lastfmApiKey: String {
        get { readCredential(.lastfmApiKey).ifBlank(bundledLastfmAPIKey) }
        set { writeCredential(.lastfmApiKey, newValue) }
    }
    public var lastfmSecret: String {
        get { readCredential(.lastfmSecret).ifBlank(bundledLastfmSecret) }
        set { writeCredential(.lastfmSecret, newValue) }
    }
    public var lastfmEndpoint: String {
        get { integrations.lastfmEndpoint }
        set { integrations.lastfmEndpoint = newValue }
    }
    public var lastfmScrobbleEnabled: Bool {
        get { integrations.lastfmScrobbleEnabled }
        set { integrations.lastfmScrobbleEnabled = newValue }
    }
    public var lastfmNowPlaying: Bool {
        get { integrations.lastfmNowPlaying }
        set { integrations.lastfmNowPlaying = newValue }
    }
    public var lastfmPrimaryArtistOnly: Bool {
        get { integrations.lastfmPrimaryArtistOnly }
        set { integrations.lastfmPrimaryArtistOnly = newValue }
    }
    public var scrobbleMinDuration: Int {
        get { integrations.scrobbleMinDuration }
        set { integrations.scrobbleMinDuration = newValue }
    }
    public var scrobbleDelayPercent: Float {
        get { integrations.scrobbleDelayPercent }
        set { integrations.scrobbleDelayPercent = newValue }
    }
    public var scrobbleDelaySeconds: Int {
        get { integrations.scrobbleDelaySeconds }
        set { integrations.scrobbleDelaySeconds = newValue }
    }
    public var listenBrainzEnabled: Bool {
        get { integrations.listenBrainzEnabled }
        set { integrations.listenBrainzEnabled = newValue }
    }
    public var listenBrainzToken: String {
        get { readCredential(.listenBrainzToken) }
        set { writeCredential(.listenBrainzToken, newValue) }
    }
    public var listenBrainzPrimaryArtistOnly: Bool {
        get { integrations.listenBrainzPrimaryArtistOnly }
        set { integrations.listenBrainzPrimaryArtistOnly = newValue }
    }

    // MARK: Spotify & Google Drive credentials

    public var spotifySpdcToken: String {
        get { readCredential(.spotifySpdcToken) }
        set { writeCredential(.spotifySpdcToken, newValue) }
    }
    public var spotifyLibraryToken: String {
        get { readCredential(.spotifyLibraryToken) }
        set { writeCredential(.spotifyLibraryToken, newValue) }
    }
    public var googleDriveToken: String {
        get { readCredential(.googleDriveToken) }
        set { writeCredential(.googleDriveToken, newValue) }
    }
    public var hasGoogleDriveToken: Bool { !googleDriveToken.isEmpty }

    nonisolated public static func spotifyLibraryCredentialKey(for profileKey: String?) -> String {
        let normalized = profileKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return CredentialKey.spotifyLibraryToken.rawValue }
        return "\(CredentialKey.spotifyLibraryToken.rawValue):\(normalized)"
    }

    public func spotifyLibraryToken(for profileKey: String?) -> String {
        let key = Self.spotifyLibraryCredentialKey(for: profileKey)
        if key == CredentialKey.spotifyLibraryToken.rawValue {
            return spotifyLibraryToken
        }
        _ = credentialRevision
        return credentialVault.readRaw(key)
    }

    public func setSpotifyLibraryToken(_ value: String, for profileKey: String?) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.spotifyLibraryCredentialKey(for: profileKey)
        if key == CredentialKey.spotifyLibraryToken.rawValue {
            spotifyLibraryToken = trimmed
            return
        }
        credentialVault.writeRaw(trimmed, forRawKey: key)
        credentialRevision &+= 1
    }

    // MARK: Discord Rich Presence

    public var discordToken: String {
        get { readCredential(.discordToken) }
        set { writeCredential(.discordToken, newValue) }
    }
    public var hasDiscordToken: Bool { !discordToken.isEmpty }
    public internal(set) var discordUsername: String {
        get { integrations.discordUsername }
        set { integrations.discordUsername = newValue }
    }
    public internal(set) var discordName: String {
        get { integrations.discordName }
        set { integrations.discordName = newValue }
    }
    public internal(set) var discordAvatar: String {
        get { integrations.discordAvatar }
        set { integrations.discordAvatar = newValue }
    }
    public var discordRpcEnabled: Bool {
        get { integrations.discordRpcEnabled }
        set { integrations.discordRpcEnabled = newValue }
    }
    public var discordUseDetails: Bool {
        get { integrations.discordUseDetails }
        set { integrations.discordUseDetails = newValue }
    }
    public var discordShowAudioQuality: Bool {
        get { integrations.discordShowAudioQuality }
        set { integrations.discordShowAudioQuality = newValue }
    }
    public var discordAdvancedMode: Bool {
        get { integrations.discordAdvancedMode }
        set { integrations.discordAdvancedMode = newValue }
    }
    public var discordStatus: String {
        get { integrations.discordStatus }
        set { integrations.discordStatus = newValue }
    }
    public var discordActivityType: String {
        get { integrations.discordActivityType }
        set { integrations.discordActivityType = newValue }
    }
    public var discordActivityName: String {
        get { integrations.discordActivityName }
        set { integrations.discordActivityName = newValue }
    }
    public var discordButton1Text: String {
        get { integrations.discordButton1Text }
        set { integrations.discordButton1Text = newValue }
    }
    public var discordButton1Visible: Bool {
        get { integrations.discordButton1Visible }
        set { integrations.discordButton1Visible = newValue }
    }
    public var discordButton2Text: String {
        get { integrations.discordButton2Text }
        set { integrations.discordButton2Text = newValue }
    }
    public var discordButton2Visible: Bool {
        get { integrations.discordButton2Visible }
        set { integrations.discordButton2Visible = newValue }
    }
    public var discordInfoDismissed: Bool {
        get { integrations.discordInfoDismissed }
        set { integrations.discordInfoDismissed = newValue }
    }

    public func setDiscordAccount(username: String, name: String, avatar: String?) {
        discordUsername = username
        discordName = name
        discordAvatar = avatar ?? ""
    }

    public func clearDiscordAccount() {
        discordToken = ""
        setDiscordAccount(username: "", name: "", avatar: nil)
    }

    // MARK: Onboarding

    public var onboardingCompleted: Bool {
        get { integrations.onboardingCompleted }
        set { integrations.onboardingCompleted = newValue }
    }
    public var onboardingDisplayName: String {
        get { integrations.onboardingDisplayName }
        set { integrations.onboardingDisplayName = newValue }
    }
}

extension String {
    fileprivate func ifBlank(_ fallback: String) -> String {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : self
    }
}
