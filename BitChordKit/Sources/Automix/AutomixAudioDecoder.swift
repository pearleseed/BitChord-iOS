// Modeled on Orchard's own AudioDecoder (https://github.com/SFG5453/Orchard)
// by way of BitChord's Android AudioDecoder, with AVAssetReader standing in
// for the platform MediaCodec path.
//
// Copyright (C) 2026 Kushagra Singh
//
// This program is free software: you can redistribute it and/or modify it
// under the terms of the GNU General Public License as published by the
// Free Software Foundation, either version 3 of the License, or (at your
// option) any later version.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General
// Public License for more details.
//
// You should have received a copy of the GNU General Public License along
// with this program. If not, see <https://www.gnu.org/licenses/>.

import AVFoundation
import BitChordCore
import Foundation
import UniformTypeIdentifiers
import os

/// Decodes a region of a track to float PCM, for ``TrackAnalyzer`` and ``VersionAudioAligner``.
///
/// Only a region: a transition only ever reads the tail of the outgoing track and the head of the
/// incoming one, and decoding a whole album's worth of audio to analyse thirty seconds of it would
/// cost battery for nothing.
///
/// A partially written file (a cached head still downloading) decodes up to within about a second
/// of where its bytes stop; see ``read(asset:track:start:end:sink:abort:)`` for why that takes a
/// second pass on iOS.
///
/// Everything here is best-effort. A container AVFoundation cannot parse (WebM/Opus among them —
/// the rendition provider should hand over an AAC/M4A, MP3, FLAC or ALAC copy), a region past the
/// end, a file that vanished — all return nil, and the caller falls back to no analysis, which the
/// transition policy already handles as its bottom rung.
///
/// Remote URLs work too: `AVAssetReader` refuses non-local assets, so a remote asset is fetched to
/// a temporary file first (see ``AutomixRemoteAudioFetcher``) and deleted after decoding.
public enum AutomixAudioDecoder {
    static let logger = BitChordLogging.logger("Automix")

    /// Where decode loops run. `copyNextSampleBuffer` decodes synchronously, so it belongs on a
    /// thread of its own rather than blocking Swift's cooperative pool for seconds at a time.
    static let decodeQueue = DispatchQueue(
        label: "com.music.bitchord.automix.decode",
        qos: .utility,
        attributes: .concurrent
    )

    /// Length the recovery re-reads start at, and the ceiling they double up to. A range that
    /// decodes in full doubles the next one; one that stops partway drops back to the start.
    /// Reaching a cut `n` seconds past the first failed read costs O(log n) reader start-ups
    /// instead of one for every second of missing audio.
    static let recoveryInitialChunkSeconds = 1.0
    static let recoveryMaxChunkSeconds = 16.0

    /// A recovery re-read that adds less than this much audio is the decoder's last partial
    /// buffer at the cut, not audio worth opening another reader for. It matters: in the
    /// simulator AVAssetReader hands back a *single frame* per start right at the truncation, so
    /// without a floor the loop walks the last few milliseconds one reader at a time — measured,
    /// thousands of reader start-ups for one truncated file.
    static let recoveryMinAdvanceSeconds = 0.01

    /// Floor for ``recoveryReaderBudget(from:to:)``: the start-ups a recovery pass may use before
    /// its range is even counted. A file that stops partway once is reached in a dozen or so, so
    /// this is what bounds a file that is broken throughout and would otherwise fall back to the
    /// old one-reader-per-second walk (or worse). Best-effort, like everything else here.
    static let recoveryMaxReaders = 64

}
