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

import BitChordCore
import Foundation
import os

/// One version of a recording the aligner can measure: a song or its music video. Maps from
/// Core's `Song` (videoId, title, localUri).
public struct VersionAlignmentTrack: Sendable, Equatable {
    public var videoId: String
    public var title: String
    /// A file on the device (`Song.localUri`), read in place when present.
    public var localURL: URL?
    /// A directly fetchable audio URL, used only when neither a local file nor a cached rendition
    /// is available: its opening is downloaded to a temporary file and measured from there.
    public var remoteAudioURL: URL?
    /// Headers every request for ``remoteAudioURL`` must carry: a resolved YouTube stream's
    /// `mediaHeaders`.
    public var remoteAudioHeaders: [String: String]

    public init(
        videoId: String,
        title: String = "",
        localURL: URL? = nil,
        remoteAudioURL: URL? = nil,
        remoteAudioHeaders: [String: String] = [:]
    ) {
        self.videoId = videoId
        self.title = title
        self.localURL = localURL
        self.remoteAudioURL = remoteAudioURL
        self.remoteAudioHeaders = remoteAudioHeaders
    }
}

/// Finds the time offset between two versions of the same track — a music video with an intro
/// skit and the studio release, say — from their audio energy envelopes, so switching between them
/// carries on from about the same spot: `target position = source position + offset`.
///
/// Feature "Switch between song and music video". Offsets are cached per pair (both directions),
/// so a second switch is instantaneous. ``status`` walks fetching → measuring → aligned/failed so
/// stats for nerds can say which happened and what the shift came out as.
public final class VersionAudioAligner: Sendable {
    static let logger = BitChordLogging.logger("Automix")

    /// Envelope hop: 100 frames per second.
    public static let hopMs = 10.0
    static let windowMs = 40.0
    /// Search up to ±40 s of drift or intro.
    public static let maxLagSeconds = 40.0
    /// Minimum normalized correlation to believe.
    static let minConfidence = 0.40
    /// How much of each version's opening is decoded.
    static let regionSeconds = 45.0
    /// The largest same-source opening is preferred once it holds at least this much; below it,
    /// any copy with more bytes wins (Android's `AudioCache.MIN_ALIGNMENT_PREFIX_BYTES`).
    public static let minAlignmentPrefixBytes: Int64 = 800 * 1024
    /// How much of a remote asset to fetch: comfortably more than ``regionSeconds`` at 256 kbps.
    static let remoteFetchBytes: Int64 = 2 * 1024 * 1024

    /// The app-wide instance. Wire ``renditions`` once Playback's cache exists.
    public static let shared = VersionAudioAligner()

    struct State: Sendable {
        var offsetCache: [String: Int64] = [:]
        var currentStatus: AlignmentStatus?
        var observers: [UUID: AsyncStream<AlignmentStatus?>.Continuation] = [:]
        var attempt: Int64 = 0
        var renditionProvider: AutomixRenditionProvider?
    }

    let state: OSAllocatedUnfairLock<State>
    let session: URLSession
    let remoteHeadPatch: (@Sendable (inout Data) -> Void)?

    /// - Parameters:
    ///   - remoteHeadPatch: applied to the opening of a fetched remote copy before it is decoded;
    ///     the app passes StreamResolution's `YouTubeMP4InitSegment.patchDurations(in:)`. See
    ///     ``AutomixRemoteAudioFetcher``.
    public init(
        renditions: AutomixRenditionProvider? = nil,
        session: URLSession = BitChordHTTP.session,
        remoteHeadPatch: (@Sendable (inout Data) -> Void)? = nil
    ) {
        self.state = OSAllocatedUnfairLock(initialState: State(renditionProvider: renditions))
        self.session = session
        self.remoteHeadPatch = remoteHeadPatch
    }

}
