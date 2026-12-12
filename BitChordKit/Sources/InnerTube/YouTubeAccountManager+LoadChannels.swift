import BitChordCore
import Foundation
import Observation

extension YouTubeAccountManager {

    // MARK: - Channels and profile details

    /// Lists the channels the active login can act as, and folds them into the stored profiles.
    public func loadChannels(force: Bool = false) async {
        guard isSignedIn, !channelsLoading else { return }
        if !force && !channels.isEmpty { return }
        channelsLoading = true
        defer { channelsLoading = false }
        let identity = listenerKey
        guard let listed = try? await repository.accountChannels(), identity == listenerKey else { return }
        channels = listed
        await persistDetectedProfiles(listed)
    }

    /// Merges listed channels into the active login's profiles.
    ///
    /// A profile captured before its channel existed carries a provisional name-hash id rather than
    /// the pageId/dataSyncId Google reports once the channel is live. The active placeholder is
    /// upgraded only when the switcher identifies the active profile.
    func persistDetectedProfiles(_ listed: [AccountChannel]) async {
        guard let accountId = activeAccountId,
            let current = store.sessions.first(where: { $0.accountId == accountId })
        else { return }
        let detected = listed.map { channel in
            YouTubeProfile(
                profileId: YouTubeAccounts.profileId(
                    pageId: channel.pageId, dataSyncId: channel.dataSyncId, name: channel.name),
                name: channel.name,
                handle: channel.subtitle,
                avatar: channel.thumbnailUrl,
                pageId: channel.pageId,
                dataSyncId: channel.dataSyncId,
                isBrandAccount: channel.pageId != nil
            )
        }
        let reportedActive = zip(listed, detected).filter { $0.0.activeOnWeb }
        let replacement =
            current.activeProfile?.isPlaceholder == true && reportedActive.count == 1
            ? reportedActive[0].1 : nil
        // The same set of profiles Android keeps, merged in place rather than re-appended so the
        // selector order stays put. A listed channel carries no jar entry; the one captured for it
        // (if any) still applies — the list only ever names channels of this same login.
        var profiles = current.profiles.filter { known in
            detected.isEmpty || !known.isPlaceholder
                || (known.profileId == current.activeProfileId && replacement == nil)
        }
        for var channel in detected {
            if let known = profiles.first(where: { $0.profileId == channel.profileId }) {
                channel.authUser = channel.authUser ?? known.authUser
            }
            profiles = profiles.replacingOrAppending(channel, by: \.profileId)
        }
        var updated = current
        updated.profiles = profiles
        updated.activeProfileId = replacement?.profileId ?? current.activeProfileId ?? profiles.first?.profileId
        store.upsertSession(updated, activate: false)
        accounts = store.sessions
        if let replacement, var selected = profiles.first(where: { $0.profileId == replacement.profileId }) {
            selected.authUser = selected.authUser ?? current.activeProfile?.authUser
            await selectProfile(accountId: accountId, profileId: selected.profileId, supplied: selected)
        }
    }

    /// Fetches the active identity's profile, and names the chosen channel with it.
    ///
    /// A channel picked in the in-app browser arrives as ids and nothing else — the page's `ytcfg`
    /// never says what the channel is called. The account menu, asked *as* that channel, answers with
    /// its name, which the stored profile then keeps.
    public func refreshAccount() async {
        let identity = listenerKey
        let fetched = try? await repository.account()
        guard identity == listenerKey else { return }
        account = fetched
        guard let fetched, selectedChannelKey != nil else { return }
        selectedChannelName = fetched.name
        guard let accountId = activeAccountId,
            var session = store.sessions.first(where: { $0.accountId == accountId })
        else { return }
        session.name = fetched.name
        session.email = fetched.email
        session.profiles = session.profiles.map { profile in
            guard profile.profileId == activeProfileId else { return profile }
            var named = profile
            named.name = fetched.name
            named.handle = fetched.email
            named.avatar = fetched.thumbnailUrl
            return named
        }
        store.upsertSession(session, activate: false)
        accounts = store.sessions
    }

    // MARK: - Helpers

    /// `operation`'s result, or nil when it doesn't finish within `limit`.
    static func withTimeout<T: Sendable>(
        _ limit: Duration, _ operation: @escaping @Sendable () async -> T
    ) async -> T? {
        await withTaskGroup(of: T?.self) { group in
            group.addTask { await operation() }
            group.addTask {
                try? await Task.sleep(for: limit)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }
}
