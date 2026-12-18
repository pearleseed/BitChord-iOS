import BitChordCore
import Foundation
import Observation

// Ports the account and profile logic of ui/MainViewModel.kt (onWebSession, selectProfile,
// stepProfile, removeAccount, loadChannels/persistDetectedProfiles, loadAccount's name upgrade,
// signOut) and the session restore in BitChordApplication.onCreate. Screen state that belongs to a
// listener (library, history, hearts) is the app's: it reacts to `onIdentityChange`.

/// How the identity requests act as just changed. Everything on screen that answers "who is asking"
/// — library, likes, playlists, history, Home — belongs to the identity being left, and stream
/// verdicts reached under one session say nothing about another.
public enum YouTubeIdentityChange: Hashable, Sendable {
    /// A login captured from the web view was validated and is now active (a fresh sign-in, or the
    /// same login pointed at another channel). `replacedListener` is true when someone was signed in
    /// before.
    case signedIn(YouTubeProfileRef, replacedListener: Bool)
    /// Another stored profile was selected.
    case profileSelected(YouTubeProfileRef)
    /// Nobody is signed in any more.
    case signedOut
}

/// The signed-in Google accounts, their YouTube identities, and which one requests act as.
///
/// One Google login can hold a Personal channel and several Brand channels, each a separate listener
/// on YouTube Music with its own library, likes and history. The manager keeps the registry (in
/// ``YouTubeAuthStore``), installs the active identity on the ``InnerTubeClient``, validates a
/// captured login before persisting any of it, and reports every identity change so the app can
/// clear and reload listener state.
@MainActor
@Observable
public final class YouTubeAccountManager {
    /// Every stored Google login.
    public internal(set) var accounts: [GoogleAccountSession] = []
    public internal(set) var activeAccountId: String?
    public internal(set) var activeProfileId: String?
    /// Whether a login that can sign requests is active.
    public internal(set) var isSignedIn = false
    /// The active identity's profile as YouTube Music reports it (name, email/handle, avatar).
    public internal(set) var account: Account?
    /// Channels the active login can act as, as last listed by ``loadChannels(force:)``.
    public internal(set) var channels: [AccountChannel] = []
    public internal(set) var channelsLoading = false
    /// The chosen profile id, or nil while acting as whatever YouTube Music serves by default.
    public internal(set) var selectedChannelKey: String?
    public internal(set) var selectedChannelName: String?

    /// Told after every identity change, once the client already acts as the new identity.
    @ObservationIgnored public var onIdentityChange: (@MainActor (YouTubeIdentityChange) -> Void)?

    @ObservationIgnored private let client: InnerTubeClient
    @ObservationIgnored let repository: YTMusicRepository
    @ObservationIgnored let store: YouTubeAuthStore
    @ObservationIgnored private let clearBrowserCookies: @MainActor () async -> Void
    @ObservationIgnored private let validationTimeout: Duration
    @ObservationIgnored private let validationRetryDelay: Duration
    @ObservationIgnored private var validatingWebSession = false
    @ObservationIgnored private var identityGeneration = 0
    @ObservationIgnored private var scopeTask: Task<Void, Never>?

    /// - Parameters:
    ///   - clearBrowserCookies: forgets the in-app browser's Google login on sign-out (the app passes
    ///     `YouTubeBrowserCookies.clearGoogleCookies(in: .defaultStore)`), so the next sign-in can
    ///     choose another account instead of being waved through as the one just signed out of.
    ///   - validationTimeout: how long a captured login may take to prove itself.
    public init(
        client: InnerTubeClient,
        repository: YTMusicRepository,
        store: YouTubeAuthStore,
        clearBrowserCookies: @escaping @MainActor () async -> Void = {},
        validationTimeout: Duration = .seconds(20),
        validationRetryDelay: Duration = .milliseconds(750)
    ) {
        self.client = client
        self.repository = repository
        self.store = store
        self.clearBrowserCookies = clearBrowserCookies
        self.validationTimeout = validationTimeout
        self.validationRetryDelay = validationRetryDelay
    }

}

extension YouTubeAccountManager {

    /// `accountId:profileId` of the active identity — the key listener caches are partitioned by.
    public var listenerKey: String? {
        guard let activeAccountId, let activeProfileId else { return nil }
        return "\(activeAccountId):\(activeProfileId)"
    }

    public var activeSession: GoogleAccountSession? {
        accounts.first { $0.accountId == activeAccountId }
    }

    public var activeProfile: YouTubeProfile? {
        activeSession?.profiles.first { $0.profileId == activeProfileId }
    }

    /// Profiles in selector order, with their accounts.
    public var profileRefs: [YouTubeProfileRef] { YouTubeAccounts.flattenedProfiles(accounts) }

    // MARK: - Startup

    /// Restores the stored session at launch and installs it on the client.
    ///
    /// The cookie first, then the chosen channel: setting the cookie clears any channel the last
    /// session was acting as. Which account that cookie acts as is then read in the background, so
    /// the answer is usually in hand before the first request needs it.
    public func restore() async {
        identityGeneration += 1
        let restored = store.activeSession
        let profile = restored?.activeProfile
        if let restored, store.activeAccountId != restored.accountId || store.activeProfileId != profile?.profileId {
            store.select(accountId: restored.accountId, profileId: profile?.profileId)
        }
        accounts = store.sessions
        activeAccountId = restored?.accountId
        activeProfileId = profile?.profileId
        isSignedIn = store.isSignedIn
        selectedChannelKey = profile?.profileId
        selectedChannelName = profile?.name
        await client.activate(cookie: restored?.cookie, profile: profile, listener: listenerKey)
        if restored != nil {
            let client = self.client
            scopeTask?.cancel()
            scopeTask = Task { await client.ensureSessionScope() }
        }
    }

    // MARK: - Web sessions

    /// A session lifted out of the in-app browser — a fresh sign-in, or the same login now pointed at
    /// a different channel. Returns whether it was accepted.
    ///
    /// The captured cookie/profile pair is validated (the account menu must answer as it) *before*
    /// anything is written: persisting first once turned a half-finished channel chooser into a
    /// durable, broken "Personal" account. Validation uses an independent client so the current
    /// listener's requests keep their own session during the check.
    @discardableResult
    public func handleWebSession(_ session: CapturedSession, mode: WebSessionMode) async -> Bool {
        guard session.loggedIn, SAPISIDAuth.hasSigningSecret(session.cookie), !validatingWebSession else {
            return false
        }
        guard mode != .switchChannel || activeAccountId != nil else { return false }
        validatingWebSession = true
        defer { validatingWebSession = false }
        let oldAccountId = activeAccountId
        let generation = identityGeneration
        let candidate = await client.makeValidationClient()
        await candidate.adoptWebSession(session)
        guard let account = await validatedAccount(on: candidate) else { return false }
        var verifiedSession = session
        verifiedSession.clientVersion = await candidate.liveWebRemixVersion
        guard generation == identityGeneration, !Task.isCancelled else { return false }

        // A channel switch is another identity under the same Google login, never a new account. For
        // a fresh sign-in, matching a non-empty email upgrades the existing entry instead of adding a
        // duplicate after cookies rotate.
        let accountId: String?
        switch mode {
        case .switchChannel:
            accountId = oldAccountId
        case .signIn:
            accountId =
                store.sessions.first {
                    !account.email.isBlankText && $0.email.caseInsensitiveCompare(account.email) == .orderedSame
                }?.accountId ?? YouTubeAccounts.sessionId(cookie: session.cookie, dataSyncId: nil)
        }
        guard let accountId else { return false }

        let previous = store.sessions.first { $0.accountId == accountId }
        let profile = YouTubeProfile(
            profileId: YouTubeAccounts.profileId(
                pageId: session.pageId, dataSyncId: session.dataSyncId, name: account.name),
            name: account.name,
            handle: account.email,
            avatar: account.thumbnailUrl,
            pageId: session.pageId,
            dataSyncId: session.dataSyncId,
            authUser: session.authUser,
            isBrandAccount: session.pageId != nil
        )
        // A real identity retires any provisional profile captured before the channel existed.
        let hasRealIdentity = profile.pageId != nil || profile.dataSyncId != nil
        let profiles = (previous?.profiles ?? [])
            .filter { known in !(hasRealIdentity && known.isPlaceholder && known.profileId != profile.profileId) }
            .replacingOrAppending(profile, by: \.profileId)
        let stored = GoogleAccountSession(
            accountId: accountId,
            cookie: session.cookie,
            name: account.name,
            email: account.email,
            profiles: profiles,
            activeProfileId: profile.profileId
        )

        let wasSignedIn = isSignedIn
        store.upsertSession(stored)
        accounts = store.sessions
        activeAccountId = accountId
        activeProfileId = profile.profileId
        selectedChannelKey = profile.profileId
        selectedChannelName = account.name
        self.account = account
        channels = []
        isSignedIn = true

        identityGeneration += 1
        let installed = identityGeneration
        await client.adoptWebSession(verifiedSession, listener: listenerKey)
        guard identityGeneration == installed else { return false }
        onIdentityChange?(
            .signedIn(
                YouTubeProfileRef(accountId: accountId, profileId: profile.profileId), replacedListener: wasSignedIn))
        // Not awaited: the login screen can close while the channel list arrives.
        Task { await self.loadChannels(force: true) }
        return true
    }

    /// Gives a temporarily unavailable account menu one retry within the validation timeout.
    private func validatedAccount(on candidate: InnerTubeClient) async -> Account? {
        let retryDelay = validationRetryDelay
        return await withDeadline(validationTimeout) {
            do {
                do {
                    return try await YTMusicRepository.readAccount(from: candidate)
                } catch let error as InnerTubeError {
                    guard case .httpStatus(let status, _) = error, [502, 503, 504].contains(status) else { throw error }
                    try await Task.sleep(for: retryDelay)
                    return try await YTMusicRepository.readAccount(from: candidate)
                }
            } catch is CancellationError {
                return nil
            } catch {
                DebugLog.w(InnerTubeClient.log, "profile validation failed: \(error.localizedDescription)")
                return nil
            }
        }.flatMap { $0 }
    }

    // MARK: - Profiles

    /// Selects an identity. `supplied` stands in for (and replaces) the stored profile with the same
    /// id — how a freshly listed channel is selected.
    public func selectProfile(accountId: String, profileId: String, supplied: YouTubeProfile? = nil) async {
        guard let source = accounts.first(where: { $0.accountId == accountId }),
            let profile = supplied ?? source.profiles.first(where: { $0.profileId == profileId })
        else { return }
        if accountId == activeAccountId && profile.profileId == activeProfileId { return }
        identityGeneration += 1
        var updated = source
        // In place, so the selector order stays put (see YouTubeAuthStore.upsertSession).
        updated.profiles = source.profiles.replacingOrAppending(profile, by: \.profileId)
        updated.activeProfileId = profile.profileId
        store.upsertSession(updated)
        store.select(accountId: accountId, profileId: profile.profileId)
        accounts = store.sessions
        activeAccountId = accountId
        activeProfileId = profile.profileId
        selectedChannelKey = profile.profileId
        selectedChannelName = profile.name
        account = nil
        await client.activate(cookie: updated.cookie, profile: profile, listener: listenerKey)
        onIdentityChange?(.profileSelected(YouTubeProfileRef(accountId: accountId, profileId: profile.profileId)))
    }

    /// Acts as `channel` (from ``channels``) under the active login.
    public func selectChannel(_ channel: AccountChannel) async {
        guard let accountId = activeAccountId else { return }
        let profile = YouTubeProfile(
            profileId: YouTubeAccounts.profileId(
                pageId: channel.pageId, dataSyncId: channel.dataSyncId, name: channel.name),
            name: channel.name,
            handle: channel.subtitle,
            avatar: channel.thumbnailUrl,
            pageId: channel.pageId,
            dataSyncId: channel.dataSyncId,
            isBrandAccount: channel.pageId != nil
        )
        await selectProfile(accountId: accountId, profileId: profile.profileId, supplied: profile)
    }

    /// Swipes to the next or previous profile. Returns false at an edge, so the avatar can play its
    /// elastic cue.
    @discardableResult
    public func stepProfile(forward: Bool) async -> Bool {
        guard
            let target = YouTubeAccounts.adjacentProfile(
                accounts, accountId: activeAccountId, profileId: activeProfileId, forward: forward)
        else {
            return false
        }
        await selectProfile(accountId: target.accountId, profileId: target.profileId)
        return true
    }

    /// Forgets one login; another becomes active, or everyone is signed out when none remain.
    public func removeAccount(_ accountId: String) async {
        let fallback = store.removeAccount(accountId)
        accounts = store.sessions
        guard let fallback else {
            await signOutCompletely()
            return
        }
        guard let profileId = fallback.activeProfileId ?? fallback.profiles.first?.profileId else { return }
        await selectProfile(accountId: fallback.accountId, profileId: profileId)
    }

    /// Signs out. With several logins stored only the current one is removed and another restored;
    /// a single login signs out entirely.
    public func signOut() async {
        if let current = activeAccountId, store.sessions.count > 1 {
            await removeAccount(current)
            return
        }
        await signOutCompletely()
    }

    private func signOutCompletely() async {
        scopeTask?.cancel()
        scopeTask = nil
        identityGeneration += 1
        store.signOut()
        await clearBrowserCookies()
        await client.setCookie(nil)
        await client.selectChannel(pageId: nil, dataSyncId: nil)
        isSignedIn = false
        account = nil
        channels = []
        selectedChannelKey = nil
        selectedChannelName = nil
        accounts = []
        activeAccountId = nil
        activeProfileId = nil
        onIdentityChange?(.signedOut)
    }
}
