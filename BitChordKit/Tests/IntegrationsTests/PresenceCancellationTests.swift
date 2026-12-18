import BitChordCore
import Testing

@testable import Integrations

@Suite("Cancelled Discord updates")
struct PresenceCancellationTests {
    @Test("A superseded observer task cannot invalidate the current track")
    func cancelledCallsLeaveGenerationAlone() async {
        let socket = DiscordGatewaySocket(token: "test")
        let client = DiscordPresenceClient(token: "test", socket: socket)
        await client.clear()
        let current = await socket.latestClientGeneration
        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await client.clear()
            let previous = Song(videoId: "a", title: "Track A", artist: "Artist A")
            await client.updateSong(previous, currentPositionMs: 0, durationMs: 180_000)
        }.value
        let after = await socket.latestClientGeneration
        #expect(after == current)
        await client.close()
    }
}
