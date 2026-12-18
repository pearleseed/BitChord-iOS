import BitChordCore
import Foundation
import InnerTube
import ListenTogether
import Observation
import PlaybackQueue

/// Owns Listen Together party session/sync and Discord Rich Presence observation.
@MainActor
@Observable
final class SocialCoordinator {
    @ObservationIgnored private var _partyStore: PartyServerStore?
    @ObservationIgnored private var _party: PartyClient?
    @ObservationIgnored private var _partyBridge: PartyPlaybackBridge?
    @ObservationIgnored private var _partySync: PartySyncCoordinator?
    @ObservationIgnored private var _listenTogether: ListenTogetherSession?
    @ObservationIgnored var discordObserver: DiscordPresenceObserver?

    private let defaultPartyServer: String
    private let accounts: YouTubeAccountManager
    private let player: PlayerController
    private let queue: PlaybackQueueController

    init(
        defaultPartyServer: String,
        accounts: YouTubeAccountManager,
        player: PlayerController,
        queue: PlaybackQueueController
    ) {
        self.defaultPartyServer = defaultPartyServer
        self.accounts = accounts
        self.player = player
        self.queue = queue
    }

    var partyStore: PartyServerStore {
        if let existing = _partyStore { return existing }
        let store = PartyServerStore.standard(defaultServer: defaultPartyServer)
        _partyStore = store
        return store
    }

    var party: PartyClient {
        if let existing = _party { return existing }
        let client = PartyClient(
            store: partyStore,
            urlSession: BitChordHTTP.session,
            identityProvider: PartyIdentityFromAccount(accounts: accounts, store: partyStore)
        )
        _party = client
        return client
    }

    var partyBridge: PartyPlaybackBridge {
        if let existing = _partyBridge { return existing }
        let bridge = PartyPlaybackBridge(player: player)
        _partyBridge = bridge
        return bridge
    }

    var partySync: PartySyncCoordinator {
        if let existing = _partySync { return existing }
        let sync = PartySyncCoordinator(
            client: party,
            bridge: partyBridge,
            stash: PartyQueueStashAdapter(queue: queue, player: player)
        )
        _partySync = sync
        return sync
    }

    var listenTogether: ListenTogetherSession {
        if let existing = _listenTogether { return existing }
        let session = ListenTogetherSession(client: party, sync: partySync, player: player)
        _listenTogether = session
        return session
    }
}
