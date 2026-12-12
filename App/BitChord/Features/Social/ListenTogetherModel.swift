import BitChordCore
import Foundation
import InnerTube
import ListenTogether
import Observation

// Ports the state ListenTogetherScreen.kt keeps in `remember { … }` — the code being typed, the
// open sheet, the last failure, the nickname, the size a new party is made at, the invite waiting
// for a server-switch consent — together with the flows it collects from `ListenTogether`. The
// screen's lambdas (`openPartyPreview`, `showInviteAfterCreate`, the confirm sheet's join) are the
// methods here, so the order of their steps can be tested without a window.

/// What the Listen Together screen needs from the party layer.
///
/// The live one wraps ``ListenTogetherSession`` and the party client (``LiveListenTogetherService``);
/// tests hand in a fake so the screen's decisions can be checked offline.
@MainActor
protocol ListenTogetherService: AnyObject {
    /// The party as the client last reported it. Read through an `@Observable`, so a view reading
    /// it redraws when it changes.
    var state: PartySessionState { get }
    /// The party's recent events, newest first.
    var activity: [PartyActivity] { get }
    /// Whether a YouTube Music account is signed in (a party needs one).
    var signedIn: Bool { get }
    /// This device's own picture for the party, if the account has one.
    var myAvatarUrl: String? { get }
    /// The built-in server's address. Never shown; only compared against.
    var defaultServer: String { get }
    /// The typed server address, or `""` when the built-in one is used.
    var customServer: String { get }
    var nickname: String { get }
    func setNickname(_ value: String)

    /// Whether there is any server to talk to at all.
    func hasServer() async -> Bool
    func serverConnection() async -> PartyServerConnectionState
    func activePartyServer() async -> String?
    func effectiveIdleServer() async -> String
    func refreshServerHealth() async
    /// Opens the socket for a membership that outlived the process.
    func ensureConnected() async
    func partyPositionMs() async -> Int64?

    func preview(code: String, server: String?) async -> Result<PartyPreview, PartyClientError>
    func createParty(nickname: String, maxMembers: Int) async -> Result<String, PartyClientError>
    func joinParty(code: String, nickname: String) async -> Result<String, PartyClientError>
    func switchParty(server: String, code: String, nickname: String) async -> PartySwitchResult
    func leaveParty() async

    func kick(memberId: String)
    func setHostOnlyControl(_ enabled: Bool)
    func setMaxMembers(_ value: Int)

    func setCustomServer(_ normalizedUrl: String) async -> PartyServerConnectionState
    func probe(_ normalizedUrl: String) async -> PartyProbeResult
}

/// Which of the party sheets is up, if any (ListenTogetherSheets.kt's `PartySheet`).
///
/// One value rather than a flag each: they are alternatives, and a set of flags that must not both
/// be true is a bug waiting for the one path that sets the second without clearing the first.
enum PartySheet: Identifiable, Hashable {
    /// Name and size, then create.
    case create
    /// Six cells, to look a party up.
    case joinCode
    /// Who is in the party this device is about to commit a slot to. `server` rides along because
    /// an invite may point at somebody's own server, and the join has to go where the preview came
    /// from.
    case confirm(PartyPreview, server: String?)
    /// A link and a square, for getting somebody else in.
    case invite

    var id: String {
        switch self {
        case .create: return "create"
        case .joinCode: return "join"
        case .confirm(let preview, let server): return "confirm:\(preview.code):\(server ?? "")"
        case .invite: return "invite"
        }
    }
}

/// An invite that names a different server than this device is using, waiting for consent.
struct PendingServerSwitch: Hashable, Identifiable {
    var code: String
    /// `""` means back to the built-in server.
    var server: String

    var id: String { "\(code)@\(server)" }
    var isSwitchToOfficial: Bool { server.isEmpty }
}
