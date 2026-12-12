import AVFoundation
import AudioCache
import AudioDSP
import Automix
import BitChordCore
import Canvas
import Downloads
import Foundation
import InnerTube
import Integrations
import ListenTogether
import Lyrics
import MediaPlayer
import NetworkLibrary
import Observation
import Playback
import PlaybackPolicy
import PlaybackQueue
import Replay
import Sources
import StreamResolution
import SwiftUI
import Theming
import WebKit

extension LyricsPreferences {
    /// The listener's lyric settings as the Lyrics module reads them.
    @MainActor
    init(settings: AppSettings) {
        // Core and Lyrics each declare `LyricsSource` with the same raw values (Android's enum
        // names); settings hold Core's, the repository takes its own.
        self.init(
            syncedLyricsEnabled: settings.syncedLyrics,
            enabledSources: Set(settings.lyricsSources.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) }),
            sourceOrder: settings.lyricsSourceOrder.compactMap { Lyrics.LyricsSource(rawValue: $0.rawValue) },
            prioritizeSyllableSync: settings.prioritizeSyllableSync,
            offsetMs: settings.lyricsOffsetMs,
            translationLanguage: settings.translationLanguage,
            blurUnfocusedLines: settings.lyricsBlur,
            paxSenixAPIKey: settings.paxSenixApiKey
        )
    }
}
