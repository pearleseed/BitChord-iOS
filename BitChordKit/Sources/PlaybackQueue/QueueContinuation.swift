import BitChordCore
import Foundation

// Ports BoundedContextRequests.kt continuation tracking and radio gating onto PlaybackQueue.

/// Tracks pagination state for an active album or playlist playback context and gates AutoPlay/radio
/// so delayed pages load before radio starts.
public struct QueueContinuation: Hashable, Sendable {
    /// One resolved continuation page and the token for the page after it, if any.
    public struct Page: Hashable, Sendable {
        public var songs: [Song]
        public var continuation: String?

        public init(songs: [Song], continuation: String? = nil) {
            self.songs = songs
            self.continuation = continuation
        }
    }

    /// Hand-off from an album or playlist screen to ``PlaybackQueueController``.
    public struct Source: Sendable {
        public var browseId: String?
        public var nextToken: String?
        public var seenTokens: Set<String>
        public var loadPage: (@Sendable (String) async throws -> Page)?

        public init(
            browseId: String? = nil,
            nextToken: String?,
            seenTokens: Set<String> = [],
            loadPage: (@Sendable (String) async throws -> Page)? = nil
        ) {
            self.browseId = browseId
            self.nextToken = nextToken
            self.seenTokens = seenTokens
            self.loadPage = loadPage
        }
    }

    /// Deduplicates playlist/album context entries across continuation boundaries and retries while
    /// preserving distinct playlist occurrences (`setVideoId`).
    struct SeenContextEntries: Hashable, Sendable {
        private var videoIds: Set<String> = []
        private var setVideoIds: Set<String> = []

        mutating func seed(_ songs: [Song]) {
            for song in songs { _ = accept(song) }
        }

        mutating func accept(_ song: Song) -> Bool {
            if let setId = QueueContinuation.normalized(song.setVideoId) {
                guard setVideoIds.insert(setId).inserted else { return false }
                videoIds.insert(song.videoId)
                return true
            }
            return videoIds.insert(song.videoId).inserted
        }
    }

    public var generation: Int
    public var browseId: String?
    public var nextToken: String?
    public var seenTokens: Set<String>
    public var isLoading: Bool
    public var isExhausted: Bool
    public var lastLoadFailed: Bool

    public init(
        generation: Int = 0,
        browseId: String? = nil,
        nextToken: String? = nil,
        seenTokens: Set<String> = [],
        isLoading: Bool = false,
        isExhausted: Bool = false,
        lastLoadFailed: Bool = false
    ) {
        self.generation = generation
        self.browseId = Self.normalized(browseId)
        self.seenTokens = Set(seenTokens.compactMap(Self.normalized))
        if let token = Self.normalized(nextToken), !self.seenTokens.contains(token), !isExhausted {
            self.nextToken = token
            self.isExhausted = false
        } else {
            self.nextToken = nil
            self.isExhausted = true
        }
        self.isLoading = isLoading
        self.lastLoadFailed = lastLoadFailed
    }

    /// True while a page request is in flight or an unexhausted continuation token remains.
    public var pendingPage: Bool {
        isLoading || (nextToken != nil && !isExhausted)
    }

    /// Whether AutoPlay/radio may start behind the current queue.
    ///
    /// Radio waits until no manual (`.userQueue`) tracks remain ahead, no continuation page is
    /// pending or loading, and the playlist/album continuation is confirmed exhausted.
    public static func mayStartRadio(hasManual: Bool, pendingPage: Bool, exhausted: Bool) -> Bool {
        !hasManual && !pendingPage && exhausted
    }

    static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// Starts loading the next unseen token, or marks the continuation exhausted if the token repeats.
    mutating func beginLoad(allowRetry: Bool = false) -> String? {
        guard !isLoading, !isExhausted else { return nil }
        if lastLoadFailed && !allowRetry { return nil }
        guard let token = nextToken else {
            isExhausted = true
            return nil
        }
        guard !seenTokens.contains(token) else {
            nextToken = nil
            isExhausted = true
            lastLoadFailed = false
            return nil
        }
        isLoading = true
        lastLoadFailed = false
        return token
    }

    /// Applies a resolved continuation page if `expectedGeneration` and `expectedBrowseId` still
    /// match this active playback context. Returns `false` for stale responses.
    mutating func applySuccess(
        token: String,
        nextContinuation: String?,
        expectedGeneration: Int,
        expectedBrowseId: String?
    ) -> Bool {
        guard generation == expectedGeneration, browseId == Self.normalized(expectedBrowseId) else {
            return false
        }
        isLoading = false
        lastLoadFailed = false
        if let normalizedToken = Self.normalized(token) {
            seenTokens.insert(normalizedToken)
        }
        if let candidate = Self.normalized(nextContinuation), !seenTokens.contains(candidate) {
            nextToken = candidate
            isExhausted = false
        } else {
            nextToken = nil
            isExhausted = true
        }
        return true
    }

    /// Records a failed page load without marking exhaustion so a retry can run without duplicates.
    mutating func applyFailure(expectedGeneration: Int, expectedBrowseId: String?) -> Bool {
        guard generation == expectedGeneration, browseId == Self.normalized(expectedBrowseId) else {
            return false
        }
        isLoading = false
        isExhausted = false
        lastLoadFailed = true
        return true
    }
}
