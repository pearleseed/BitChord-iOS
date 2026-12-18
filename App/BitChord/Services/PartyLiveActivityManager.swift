import ActivityKit
import Foundation
import ListenTogether

/// Coordinates the Listen Together Live Activity lifecycle on iPhone without disturbing unit tests.
@MainActor
final class PartyLiveActivityManager {
    nonisolated static func attributes(from state: PartySessionState) -> PartyLiveActivityAttributes? {
        guard state.inParty, let roomCode = state.code, !roomCode.isEmpty else { return nil }
        let hostName = state.members.first(where: \.isHost)?.displayName ?? ""
        return PartyLiveActivityAttributes(roomCode: roomCode, hostName: hostName)
    }

    nonisolated static func contentState(from state: PartySessionState) -> PartyLiveActivityAttributes.ContentState {
        PartyLiveActivityAttributes.ContentState(
            trackTitle: state.playback.track?.title ?? "",
            artistName: state.playback.track?.artist ?? "",
            memberCount: state.members.count,
            isPlaying: state.playback.isPlaying,
            isHost: state.you?.isHost == true
        )
    }

    func sync(with state: PartySessionState) async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard let attributes = Self.attributes(from: state),
            ActivityAuthorizationInfo().areActivitiesEnabled
        else {
            await endAll()
            return
        }

        let content = ActivityContent(
            state: Self.contentState(from: state),
            staleDate: Date().addingTimeInterval(300),
            relevanceScore: state.playback.isPlaying ? 100 : 50
        )

        var activeMatch: Activity<PartyLiveActivityAttributes>?
        for activity in Activity<PartyLiveActivityAttributes>.activities {
            if activeMatch == nil && activity.attributes.roomCode == attributes.roomCode {
                activeMatch = activity
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }

        if let activeMatch {
            await activeMatch.update(content)
        } else {
            _ = try? Activity<PartyLiveActivityAttributes>.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
        }
    }

    func endAll() async {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        for activity in Activity<PartyLiveActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
