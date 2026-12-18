import ActivityKit
import Foundation

/// Live Activity attributes shared between the host app (`BitChord`) and `BitChordWidgetExtension`
/// for displaying an active Listen Together session on the Lock Screen and Dynamic Island.
struct PartyLiveActivityAttributes: ActivityAttributes, Sendable {
    var roomCode: String
    var hostName: String

    struct ContentState: Codable, Hashable, Sendable {
        var trackTitle: String
        var artistName: String
        var memberCount: Int
        var isPlaying: Bool
        var isHost: Bool
    }
}
