import Foundation
import Observation

/// Domain store for WebDAV, SMB, scrobbling, Discord, and onboarding preferences.
@MainActor
@Observable
public final class IntegrationPreferences {
    @ObservationIgnored private let io: DefaultsPreferenceIO

    public var webdavUrl: String = "" {
        didSet { io.write(.webdavUrl, webdavUrl) }
    }
    public var webdavUsername: String = "" {
        didSet { io.write(.webdavUsername, webdavUsername) }
    }
    public var smbHost: String = "" {
        didSet { io.write(.smbHost, smbHost) }
    }
    public var smbShare: String = "" {
        didSet { io.write(.smbShare, smbShare) }
    }
    public var smbBasePath: String = "" {
        didSet { io.write(.smbBasePath, smbBasePath) }
    }
    public var smbUsername: String = "" {
        didSet { io.write(.smbUsername, smbUsername) }
    }

    public var lastfmEnabled: Bool = false {
        didSet { io.write(.lastfmEnabled, lastfmEnabled) }
    }
    public var lastfmUsername: String = "" {
        didSet { io.write(.lastfmUsername, lastfmUsername) }
    }
    public var lastfmEndpoint: String = "" {
        didSet { io.write(.lastfmEndpoint, lastfmEndpoint) }
    }
    public var lastfmScrobbleEnabled: Bool = false {
        didSet {
            io.write(.lastfmScrobbleEnabled, lastfmScrobbleEnabled)
            if !lastfmScrobbleEnabled && lastfmNowPlaying { lastfmNowPlaying = false }
        }
    }
    public var lastfmNowPlaying: Bool = false {
        didSet {
            if lastfmNowPlaying && !lastfmScrobbleEnabled {
                lastfmNowPlaying = false
                return
            }
            io.write(.lastfmNowPlaying, lastfmNowPlaying)
        }
    }
    public var lastfmPrimaryArtistOnly: Bool = false {
        didSet { io.write(.lastfmPrimaryArtistOnly, lastfmPrimaryArtistOnly) }
    }
    public var scrobbleMinDuration: Int = 30 {
        didSet { io.write(.scrobbleMinDuration, scrobbleMinDuration) }
    }
    public var scrobbleDelayPercent: Float = 0.5 {
        didSet { io.write(.scrobbleDelayPercent, scrobbleDelayPercent) }
    }
    public var scrobbleDelaySeconds: Int = 180 {
        didSet { io.write(.scrobbleDelaySeconds, scrobbleDelaySeconds) }
    }
    public var listenBrainzEnabled: Bool = false {
        didSet { io.write(.listenBrainzEnabled, listenBrainzEnabled) }
    }
    public var listenBrainzPrimaryArtistOnly: Bool = false {
        didSet { io.write(.listenBrainzPrimaryArtistOnly, listenBrainzPrimaryArtistOnly) }
    }

    public var discordUsername: String = "" {
        didSet { io.write(.discordUsername, discordUsername) }
    }
    public var discordName: String = "" {
        didSet { io.write(.discordName, discordName) }
    }
    public var discordAvatar: String = "" {
        didSet { io.write(.discordAvatar, discordAvatar) }
    }
    public var discordRpcEnabled: Bool = true {
        didSet { io.write(.discordRpcEnabled, discordRpcEnabled) }
    }
    public var discordUseDetails: Bool = false {
        didSet { io.write(.discordUseDetails, discordUseDetails) }
    }
    public var discordShowAudioQuality: Bool = true {
        didSet { io.write(.discordShowAudioQuality, discordShowAudioQuality) }
    }
    public var discordAdvancedMode: Bool = false {
        didSet { io.write(.discordAdvancedMode, discordAdvancedMode) }
    }
    public var discordStatus: String = "online" {
        didSet { io.write(.discordStatus, discordStatus) }
    }
    public var discordActivityType: String = "listening" {
        didSet { io.write(.discordActivityType, discordActivityType) }
    }
    public var discordActivityName: String = "" {
        didSet { io.write(.discordActivityName, discordActivityName) }
    }
    public var discordButton1Text: String = "" {
        didSet { io.write(.discordButton1Text, discordButton1Text) }
    }
    public var discordButton1Visible: Bool = true {
        didSet { io.write(.discordButton1Visible, discordButton1Visible) }
    }
    public var discordButton2Text: String = "" {
        didSet { io.write(.discordButton2Text, discordButton2Text) }
    }
    public var discordButton2Visible: Bool = true {
        didSet { io.write(.discordButton2Visible, discordButton2Visible) }
    }
    public var discordInfoDismissed: Bool = false {
        didSet { io.write(.discordInfoDismissed, discordInfoDismissed) }
    }

    public var onboardingCompleted: Bool = false {
        didSet { io.write(.onboardingCompleted, onboardingCompleted) }
    }
    public var onboardingDisplayName: String = "" {
        didSet { io.write(.onboardingDisplayName, onboardingDisplayName) }
    }

    init(io: DefaultsPreferenceIO) {
        self.io = io
    }

    func readAll() {
        webdavUrl = io.readString(.webdavUrl) ?? ""
        webdavUsername = io.readString(.webdavUsername) ?? ""
        smbHost = io.readString(.smbHost) ?? ""
        smbShare = io.readString(.smbShare) ?? ""
        smbBasePath = io.readString(.smbBasePath) ?? ""
        smbUsername = io.readString(.smbUsername) ?? ""

        lastfmEnabled = io.readBool(.lastfmEnabled, default: false)
        lastfmUsername = io.readString(.lastfmUsername) ?? ""
        lastfmEndpoint = io.readString(.lastfmEndpoint) ?? ""
        lastfmScrobbleEnabled = io.readBool(.lastfmScrobbleEnabled, default: false)
        lastfmNowPlaying = io.readBool(.lastfmNowPlaying, default: false) && lastfmScrobbleEnabled
        lastfmPrimaryArtistOnly = io.readBool(.lastfmPrimaryArtistOnly, default: false)
        scrobbleMinDuration = io.readInt(.scrobbleMinDuration, default: 30)
        scrobbleDelayPercent = io.readFloat(.scrobbleDelayPercent, default: 0.5)
        scrobbleDelaySeconds = io.readInt(.scrobbleDelaySeconds, default: 180)
        listenBrainzEnabled = io.readBool(.listenBrainzEnabled, default: false)
        listenBrainzPrimaryArtistOnly = io.readBool(.listenBrainzPrimaryArtistOnly, default: false)

        discordUsername = io.readString(.discordUsername) ?? ""
        discordName = io.readString(.discordName) ?? ""
        discordAvatar = io.readString(.discordAvatar) ?? ""
        discordRpcEnabled = io.readBool(.discordRpcEnabled, default: true)
        discordUseDetails = io.readBool(.discordUseDetails, default: false)
        discordShowAudioQuality = io.readBool(.discordShowAudioQuality, default: true)
        discordAdvancedMode = io.readBool(.discordAdvancedMode, default: false)
        discordStatus = io.readString(.discordStatus) ?? "online"
        discordActivityType = io.readString(.discordActivityType) ?? "listening"
        discordActivityName = io.readString(.discordActivityName) ?? ""
        discordButton1Text = io.readString(.discordButton1Text) ?? ""
        discordButton1Visible = io.readBool(.discordButton1Visible, default: true)
        discordButton2Text = io.readString(.discordButton2Text) ?? ""
        discordButton2Visible = io.readBool(.discordButton2Visible, default: true)
        discordInfoDismissed = io.readBool(.discordInfoDismissed, default: false)

        onboardingCompleted = io.readBool(.onboardingCompleted, default: false)
        onboardingDisplayName = io.readString(.onboardingDisplayName) ?? ""
    }
}
