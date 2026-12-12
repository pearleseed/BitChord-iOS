import BitChordCore
import Foundation
import os

/// The keyless Apple route as a `LyricsProvider` (`LyricsSource.paxSenix`).
struct PaxSenixAppleRoute: LyricsProvider {
    let provider: PaxSenixProvider
    func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        await provider.lyrics(
            title: request.title, artist: request.artist, durationMs: request.durationMs, album: request.album)?.answer
    }
}

/// `LyricsSource.paxSenixSpotify`.
struct PaxSenixSpotifyRoute: LyricsProvider {
    let provider: PaxSenixProvider
    func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        await provider.spotifyLyrics(title: request.title, artist: request.artist, durationMs: request.durationMs)?
            .answer
    }
}

/// `LyricsSource.paxSenixMusixmatch`.
struct PaxSenixMusixmatchRoute: LyricsProvider {
    let provider: PaxSenixProvider
    func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        await provider.musixmatchLyrics(title: request.title, artist: request.artist, durationMs: request.durationMs)?
            .answer
    }
}
