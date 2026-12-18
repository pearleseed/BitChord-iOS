import BitChordCore
import Foundation
import InnerTube
import ListenTogether
import Observation

@MainActor
@Observable
final class ListenTogetherModel {
    @ObservationIgnored let service: ListenTogetherService

    /// Six characters at most, letters and digits, upper-cased as typed.
    var codeInput = ""
    var busy = false
    /// The last attempt's message. Shown inside the sheet that produced it, or under the page when
    /// no sheet is up.
    var failure: String?
    var nickname: String
    /// The size a new party is made at, 2…10.
    var maxMembers = PartyLimits.defaultMaxMembers
    var pendingServerSwitch: PendingServerSwitch?
    var sheet: PartySheet?
    /// The server health line the row and the top bar read.
    private(set) var connection: PartyServerConnectionState = .checking
    var customServer: String
    var hasServer = true
    /// The server the running party lives on, for the invite link.
    private(set) var activeServer: String?
    @ObservationIgnored private var handlingInvite = false
    /// An invite that arrived while a lookup or join of the user's own was running: taken when
    /// that finishes, instead of waiting for the page to be reopened.
    @ObservationIgnored private var heldInvite: (code: String, server: String?)?

    /// How long the newly made party sits on screen before the invite rises over it: long enough
    /// to be a page that was arrived at, short enough that nobody has started reading it yet.
    @ObservationIgnored var inviteDelay: Duration = .seconds(1)
    /// How long a sheet takes to go down, so the invite is a fresh sheet sliding up rather than a
    /// swap of contents under a drawer that never moved.
    @ObservationIgnored var sheetDismissDelay: Duration = .milliseconds(350)

    init(service: ListenTogetherService) {
        self.service = service
        nickname = service.nickname
        customServer = service.customServer
    }

    // MARK: What the page reads

    var state: PartySessionState { service.state }
    var activity: [PartyActivity] { service.activity }
    var signedIn: Bool { service.signedIn }
    var inParty: Bool { state.inParty }
    var isHost: Bool { state.you?.isHost == true }
    var myAvatarUrl: String? { service.myAvatarUrl }

    /// Create and Join are offered only to a signed-in device that has a server.
    var canStart: Bool { signedIn && hasServer }

    /// The line under the page: the last failure, else the party's own error — only while no
    /// sheet is up, since a sheet already shows its failure and a line under it cannot be read.
    var pageError: String? {
        guard sheet == nil else { return nil }
        return failure ?? state.error
    }

    /// The host's "−": never below two, nor below the people already in.
    var canShrinkParty: Bool { state.maxMembers > max(2, state.members.count) }
    var canGrowParty: Bool { state.maxMembers < PartyLimits.maxMembers }

    /// The invite URL for `code`, pointing at whichever server holds the party.
    func inviteLink(for code: String) -> String {
        guard let host = activeServer, host != service.defaultServer else {
            return JamInviteLink.url(code: code)
        }
        return JamInviteLink.url(code: code, customServer: host)
    }

    /// What the system share sheet sends: the link and the spoken-aloud code together.
    var shareMessage: String? {
        guard let code = state.code else { return nil }
        return inviteLink(for: code) + "\n\n" + tr(.listenTogetherShareText(code))
    }

    // MARK: Lifecycle

    /// The screen appeared: a membership outlives the process, the socket does not, so it is
    /// opened now rather than on every cold start. The server's health is looked at too.
    func appeared() async {
        await service.ensureConnected()
        await refreshServer()
    }

    func refreshServer() async {
        await service.refreshServerHealth()
        connection = await service.serverConnection()
        hasServer = await service.hasServer()
        activeServer = await service.activePartyServer()
        customServer = service.customServer
    }

    /// Re-reads what the store and client hold after something changed them elsewhere.
    func syncFromService() async {
        activeServer = await service.activePartyServer()
        customServer = service.customServer
        connection = await service.serverConnection()
    }

    // MARK: Nickname and code

    func setNickname(_ value: String) {
        nickname = String(value.prefix(80))
        service.setNickname(nickname)
    }

    /// Typing is the retry: the old verdict goes as soon as the code is being corrected.
    func setCode(_ typed: String) {
        codeInput = String(typed.filter { $0.isLetter || $0.isNumber }.uppercased().prefix(PartyLimits.codeLength))
        failure = nil
    }

    func setNewPartySize(_ value: Int) {
        maxMembers = min(max(value, 2), PartyLimits.maxMembers)
    }

    // MARK: Sheets

    func openCreate() {
        failure = nil
        sheet = .create
    }

    func openJoin() {
        failure = nil
        sheet = .joinCode
    }

    func openInvite() {
        sheet = .invite
    }

    /// A sheet closed with its message unread is still read.
    func sheetDismissed() {
        sheet = nil
        failure = nil
    }

    // MARK: Create, preview, join

    func createParty() async {
        busy = true
        failure = nil
        let result = await service.createParty(nickname: nickname, maxMembers: maxMembers)
        busy = false
        if case .failure(let error) = result {
            failure = error.displayMessage
            await takeHeldInvite()
            return
        }
        activeServer = await service.activePartyServer()
        await showInviteAfterCreate()
        await takeHeldInvite()
    }

    /// Hands the create sheet over to the invite sheet with the party page visible in between: the
    /// create sheet goes down, a beat with nothing over the page (which has just become a
    /// different page), and only then the invite — unless something else was opened meanwhile,
    /// since a drawer nobody asked for is worse than not being offered the link.
    func showInviteAfterCreate() async {
        sheet = nil
        try? await Task.sleep(for: sheetDismissDelay + inviteDelay)
        if sheet == nil, inParty { sheet = .invite }
    }

    /// Taken once the flow that held it up has put its own result on screen, so the two don't
    /// race for the sheet: the invite, being the later request, is the one left showing.
    private func takeHeldInvite() async {
        guard let held = heldInvite else { return }
        heldInvite = nil
        await handleInvite(code: held.code, server: held.server)
    }

    /// Looks a party up and puts its faces on screen rather than joining it. Both doors in — a
    /// tapped link and six characters typed — come through here.
    func openPartyPreview(code: String, server: String?) async {
        busy = true
        failure = nil
        let result = await service.preview(code: code, server: server)
        busy = false
        switch result {
        case .success(let preview): sheet = .confirm(preview, server: server)
        case .failure(let error): failure = error.displayMessage
        }
        await takeHeldInvite()
    }

    func submitCode() async {
        guard codeInput.count == PartyLimits.codeLength else { return }
        await openPartyPreview(code: codeInput, server: nil)
    }

    /// The confirm sheet's Join. A server named on the invite always wins; otherwise, already being
    /// in a party means a switch, which keeps this device where it is if the new party turns it
    /// away.
    func confirmJoin(_ preview: PartyPreview, server: String?) async {
        busy = true
        failure = nil
        let problem: String?
        if server != nil || inParty {
            let target = PartyServerConfig.resolveSwitchTarget(
                inviteServer: server, customServer: service.customServer,
                idleServer: await service.effectiveIdleServer()
            )
            switch await service.switchParty(server: target, code: preview.code, nickname: nickname) {
            case .success: problem = nil
            case .targetFailedRecovered(_, let error): problem = error
            case .targetFailedNoParty(let error): problem = error
            }
        } else {
            switch await service.joinParty(code: preview.code, nickname: nickname) {
            case .success: problem = nil
            case .failure(let error): problem = error.displayMessage
            }
        }
        failure = problem
        busy = false
        if problem == nil {
            codeInput = ""
            sheet = nil
            await syncFromService()
        }
        await takeHeldInvite()
    }

    func leave() async {
        await service.leaveParty()
        await syncFromService()
    }

    // MARK: Host controls

    func setPartySize(_ value: Int) { service.setMaxMembers(value) }
    func setHostOnlyControl(_ enabled: Bool) { service.setHostOnlyControl(enabled) }
    func kick(_ member: PartyMember) { service.kick(memberId: member.memberId) }

    // MARK: Invites

    /// An invite link was opened. A link tap is already an explicit request to join, so it goes
    /// straight to the confirm sheet — unless it names a different server than this device is
    /// using, which needs consent first. Returns whether the invite was consumed (one that lands
    /// mid-lookup is held and taken as soon as the lookup ends); a signed-out device keeps it
    /// waiting (and the code filled in) while the sign-in page is open.
    @discardableResult
    func handleInvite(code: String, server: String?) async -> Bool {
        codeInput = code
        // One at a time: the page hands the invite over from more than one place (appearing, a
        // sign-in finishing, the router's value changing), and `busy` is only raised once the
        // server lookups below have been awaited — two callers would both get past it and look
        // the same party up twice. The second is told "not taken"; the first one takes it.
        guard signedIn, !handlingInvite else { return false }
        if busy {
            heldInvite = (code, server)
            return true
        }
        handlingInvite = true
        defer { handlingInvite = false }
        var activeRaw = await service.activePartyServer()
        if activeRaw == nil { activeRaw = await service.effectiveIdleServer() }
        let active = PartyServerConfig.normalizeServerBase(activeRaw ?? "")
        let target = server.map(PartyServerConfig.normalizeServerBase)

        if let target, !target.isEmpty {
            if target.caseInsensitiveCompare(active) != .orderedSame {
                pendingServerSwitch = PendingServerSwitch(code: code, server: target)
                return true
            }
        } else if !service.customServer.isEmpty {
            pendingServerSwitch = PendingServerSwitch(code: code, server: "")
            return true
        }

        if state.code?.caseInsensitiveCompare(code) == .orderedSame { return true }
        await openPartyPreview(code: code, server: target)
        return true
    }

    /// The server-switch dialog's "Switch and join": consent to talk to another server at all. The
    /// next step is the same confirm sheet as any other invite, not a join.
    func acceptServerSwitch() async {
        guard let pending = pendingServerSwitch else { return }
        pendingServerSwitch = nil
        await openPartyPreview(code: pending.code, server: pending.server.isEmpty ? nil : pending.server)
    }

    func declineServerSwitch() {
        pendingServerSwitch = nil
    }
}

// MARK: - Presentation helpers

extension PartyServerURLError {
    /// ListenTogetherScreen.kt's `ServerUrlError.toMessageRes`.
    var message: String {
        switch self {
        case .whitespace: return tr(.listenTogetherErrWhitespace)
        case .invalidScheme, .invalidHost, .malformed: return tr(.listenTogetherInvalidServerUrl)
        case .invalidPort: return tr(.listenTogetherErrInvalidPort)
        case .invalidPath: return tr(.listenTogetherErrInvalidPath)
        case .hasQuery: return tr(.listenTogetherErrNoQuery)
        case .hasFragment: return tr(.listenTogetherErrNoFragment)
        }
    }
}

enum PartyText {
    /// `m:ss`, as the party's position is read out (ListenTogetherScreen.kt's `elapsed`).
    static func elapsed(_ milliseconds: Int64) -> String {
        let total = max(milliseconds / 1000, 0)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /// Whether this device is actually keeping up, and how well (`connectionLine`).
    static func connectionLine(_ state: PartySessionState) -> String {
        if state.connection != .live { return tr(.listenTogetherReconnecting) }
        // Live, but the clock not yet measured: the position is the server's last word on it.
        if !state.clockSynced { return tr(.listenTogetherSyncingClock) }
        return tr(.listenTogetherInSync(Int(state.roundTripMs)))
    }

    /// The subtitle of the Now playing row: artist · position / duration, then the sync line.
    static func nowPlayingSubtitle(_ state: PartySessionState, positionMs: Int64) -> String {
        let connection = connectionLine(state)
        guard let track = state.playback.track else { return connection }
        var line = ""
        if !track.artist.isEmpty { line += track.artist + " · " }
        line += elapsed(positionMs)
        if let duration = track.durationMs { line += " / " + elapsed(duration) }
        return line + "\n" + connection
    }

    /// One line of the activity log: `[HH:mm:ss] who: what`.
    static func activityLine(_ entry: PartyActivity, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm:ss"
        let stamp = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(entry.atMs) / 1000))
        return "[\(stamp)] \(entry.actorName): \(entry.detail.isEmpty ? entry.action : entry.detail)"
    }

    /// The first letter of a name, for a face with no picture.
    static func initial(_ name: String) -> String {
        name.first.map { String($0).uppercased() } ?? ""
    }
}
