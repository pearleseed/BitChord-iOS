import AudioCache
import BitChordCore
import Foundation
import InnerTube
import NetworkLibrary
import Sources

struct NetworkShareAudioSource: AudioRangeDataSource {
    let contentInfoProvider: @Sendable () async throws -> RemoteContentInfo
    let reader: @Sendable (Range<Int64>) async throws -> Data
    init(
        contentInfo: @escaping @Sendable () async throws -> RemoteContentInfo,
        read: @escaping @Sendable (Range<Int64>) async throws -> Data
    ) {
        contentInfoProvider = contentInfo
        reader = read
    }
    func contentInfo() async throws -> AudioContentInfo {
        let info = try await contentInfoProvider()
        return AudioContentInfo(
            contentLength: info.contentLength,
            mimeType: info.mimeType ?? RemoteMimeTypes.mimeType(forExtension: info.fileExtension))
    }
    func read(_ range: Range<Int64>) async throws -> Data { try await reader(range) }
}

struct TrackMatcherVersions: SongVersionMatching {
    func searchQueries(for song: Song) -> [String] { TrackMatcher.queries(TrackMatcher.targetOf(song)) }
    func bestMatch(among candidates: [Song], for song: Song) -> Song? {
        TrackMatcher.best(candidates, TrackMatcher.targetOf(song))
    }
    func bestOfficialAudio(forVideo song: Song, among candidates: [Song]) -> Song? {
        TrackMatcher.bestOfficialAudioForVideo(candidates, TrackMatcher.targetOf(song))
    }
}
