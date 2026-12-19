import BitChordCore
import Foundation
import os

// Ports playback/LastPlayed.kt onto Core's JSONFileStore.

/// The queue as it was when the app last ran: what restores playback after the process dies.
public struct LastPlayedSnapshot: Hashable, Sendable {
    public var songs: [Song]
    /// Index of the current entry in ``songs``; always valid.
    public var index: Int
    public var positionMs: Int64
    /// Entry id of the current entry in ``songs``, preserved to disambiguate duplicate `videoId`s.
    public var currentEntryId: String?

    public init(songs: [Song], index: Int, positionMs: Int64, currentEntryId: String? = nil) {
        self.songs = songs
        self.index = index
        self.positionMs = positionMs
        self.currentEntryId = currentEntryId ?? (songs.indices.contains(index) ? songs[index].queueEntryId : nil)
    }
}

/// A bounded queue snapshot for restoring playback after the app is killed.
///
/// Queue contents are serialized only when the queue itself changes. The frequently changing index
/// and position are stored separately, in a file of their own, so progress sampling never walks or
/// serializes the song list. At most 25 previous entries, the current one and 50 upcoming ones are
/// kept, whatever the size of the live queue.
///
/// Writes mirror SharedPreferences' `apply`/`commit`: the ordinary saves are encoded on the caller
/// and written in order on a background queue; the `…Immediately` ones return once the data is on
/// disk. Reads wait for pending writes, so a load always sees the last save.
///
/// The write queue belongs to the directory, not to the instance: every store opened on the same
/// directory shares one, so a second store (a relaunched controller, the party stash's fallback
/// read) never reads the files while an earlier store's write to them is still pending, and two
/// stores' writes never interleave.
public final class LastPlayedStore: Sendable {
    /// Upcoming entries kept after the current one.
    public static let keepAhead = 50

    static let queueFile = "last_played_queue.json"
    static let stateFile = "last_played_state.json"

    private final class DirectoryState: Sendable {
        struct Pending: Sendable {
            var hasQueue: Bool?
            var queue: StoredQueue?
            var state: StoredState?
            var mergeState = false
            var clearPending = false
            var cachedSnapshot: LastPlayedSnapshot?
            var hasCachedSnapshot = false
            var drainScheduled = false
            var lastWrittenState: StoredState?
        }

        let writer: DispatchQueue
        let state = OSAllocatedUnfairLock(initialState: Pending())

        init(label: String) {
            self.writer = DispatchQueue(label: label, qos: .utility)
        }
    }

    private let store: JSONFileStore
    private let dirState: DirectoryState

    public init(store: JSONFileStore) {
        self.store = store
        self.dirState = Self.directoryState(for: store.directory)
    }

    private static let directoryStates = OSAllocatedUnfairLock(initialState: [String: DirectoryState]())

    private static func directoryState(for directory: URL) -> DirectoryState {
        let key = directory.standardizedFileURL.resolvingSymlinksInPath().path
        return directoryStates.withLock { map in
            if let existing = map[key] { return existing }
            let created = DirectoryState(label: "com.music.bitchord.PlaybackQueue.LastPlayed")
            map[key] = created
            return created
        }
    }

    /// The store the app uses: `Application Support/BitChord/Playback`.
    public static func standard() -> LastPlayedStore {
        LastPlayedStore(store: .applicationSupport("Playback"))
    }

    /// The slice of a queue of `size` entries, playing `index`, that is persisted: at most
    /// ``QueueHistory/maxEntries`` before the current entry and ``keepAhead`` after it.
    public static func window(size: Int, index: Int) -> Range<Int> {
        guard size > 0 else { return 0..<0 }
        let safe = min(max(index, 0), size - 1)
        let start = max(safe - QueueHistory.maxEntries, 0)
        return start..<min(safe + 1 + keepAhead, size)
    }

    /// Persists the bounded window of `songs` around `index`. An empty queue clears the snapshot.
    public func saveQueue(_ songs: [Song], index: Int) {
        guard let (queue, windowIndex) = encodeWindow(songs, index: index) else {
            if songs.isEmpty { clear() }
            return
        }
        let entryId = queue.tracks[windowIndex].queueEntryId
        let nextState = StoredState(index: windowIndex, positionMs: nil, currentEntryId: entryId)
        enqueueMutation { pending in
            pending.hasQueue = true
            pending.clearPending = false
            pending.queue = queue
            let preservedPosition = pending.state?.positionMs ?? pending.cachedSnapshot?.positionMs ?? 0
            pending.state = nextState
            pending.mergeState = true
            let migrated = QueueWindowPlan.canonicalEntries(queue.tracks) { idx, _ in "legacy-\(idx)" }
            pending.cachedSnapshot = LastPlayedSnapshot(
                songs: migrated,
                index: windowIndex,
                positionMs: max(preservedPosition, 0),
                currentEntryId: migrated[windowIndex].queueEntryId
            )
            pending.hasCachedSnapshot = true
        }
    }

    /// Schedules an immediate coalesced replacement of the snapshot without blocking `@MainActor`.
    public func saveQueueImmediately(_ songs: [Song], index: Int, positionMs: Int64) {
        guard let (queue, windowIndex) = encodeWindow(songs, index: index) else {
            if songs.isEmpty { clearImmediately() }
            return
        }
        let clampedPos = max(positionMs, 0)
        let entryId = queue.tracks[windowIndex].queueEntryId
        let nextState = StoredState(index: windowIndex, positionMs: clampedPos, currentEntryId: entryId)
        enqueueMutation { pending in
            pending.hasQueue = true
            pending.clearPending = false
            pending.queue = queue
            pending.state = nextState
            pending.mergeState = false
            let migrated = QueueWindowPlan.canonicalEntries(queue.tracks) { idx, _ in "legacy-\(idx)" }
            pending.cachedSnapshot = LastPlayedSnapshot(
                songs: migrated,
                index: windowIndex,
                positionMs: clampedPos,
                currentEntryId: migrated[windowIndex].queueEntryId
            )
            pending.hasCachedSnapshot = true
        }
    }

    /// Updates only the index and position: no queue conversion or JSON of songs. Ignored while no
    /// queue is saved, so a stale position can't outlive the queue it belonged to.
    public func savePlaybackState(index: Int, positionMs: Int64, currentEntryId: String? = nil) {
        guard currentHasQueue() else { return }
        let safeIndex = max(index, 0)
        let safePos = max(positionMs, 0)
        let nextState = StoredState(index: safeIndex, positionMs: safePos, currentEntryId: currentEntryId)
        enqueueMutation { pending in
            pending.state = nextState
            pending.mergeState = false
            if var cached = pending.cachedSnapshot, !cached.songs.isEmpty {
                let clampedIndex = min(safeIndex, cached.songs.count - 1)
                cached.index = clampedIndex
                cached.positionMs = safePos
                cached.currentEntryId = currentEntryId ?? cached.songs[clampedIndex].queueEntryId
                pending.cachedSnapshot = cached
            }
        }
    }

    /// The saved snapshot, or nil when there is none or it can't be read.
    public func load() -> LastPlayedSnapshot? {
        let cached: (valid: Bool, snapshot: LastPlayedSnapshot?) = dirState.state.withLock { pending in
            if pending.hasCachedSnapshot {
                return (true, pending.cachedSnapshot)
            }
            return (false, nil)
        }
        if cached.valid {
            return cached.snapshot
        }
        let loaded = readFromDisk()
        dirState.state.withLock { pending in
            if !pending.hasCachedSnapshot {
                pending.cachedSnapshot = loaded
                pending.hasCachedSnapshot = true
                if pending.hasQueue == nil {
                    pending.hasQueue = loaded != nil
                }
            }
        }
        return loaded
    }

    public func clear() {
        enqueueMutation { pending in
            pending.hasQueue = false
            pending.clearPending = true
            pending.queue = nil
            pending.state = nil
            pending.mergeState = false
            pending.cachedSnapshot = nil
            pending.hasCachedSnapshot = true
        }
    }

    /// Removes a stale queue before another one is installed, coalesced off `@MainActor`.
    public func clearImmediately() {
        clear()
    }

    /// Waits for every pending write without blocking the caller's thread.
    public func flushAsync() async {
        await withCheckedContinuation { continuation in
            dirState.writer.async {
                self.drainPendingOnWriter()
                continuation.resume()
            }
        }
    }

    /// Synchronous barrier for non-async callers and legacy tests. Prefer ``flushAsync()`` from
    /// async contexts and app background hooks.
    public func flush() {
        dirState.writer.sync {
            drainPendingOnWriter()
        }
    }
}

// MARK: - Serialized persistence

extension LastPlayedStore {
    private func enqueueMutation(_ mutate: (inout DirectoryState.Pending) -> Void) {
        let shouldSchedule: Bool = dirState.state.withLockUnchecked { pending in
            mutate(&pending)
            if pending.drainScheduled { return false }
            pending.drainScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        dirState.writer.async { [self] in
            drainPendingOnWriter()
        }
    }

    private func drainPendingOnWriter() {
        while true {
            let batch: (clear: Bool, queue: StoredQueue?, state: StoredState?, merge: Bool)? =
                dirState.state.withLock { pending in
                    guard pending.clearPending || pending.queue != nil || pending.state != nil else {
                        pending.drainScheduled = false
                        return nil
                    }
                    let taken = (pending.clearPending, pending.queue, pending.state, pending.mergeState)
                    pending.clearPending = false
                    pending.queue = nil
                    pending.state = nil
                    pending.mergeState = false
                    return taken
                }
            guard let batch else { return }
            // Only the serial writer updates this marker. A queue replacement changes
            // what the same index means, even when its position happens to match.
            if batch.clear || batch.queue != nil {
                dirState.state.withLock { $0.lastWrittenState = nil }
            }
            if batch.clear {
                try? store.remove(Self.queueFile)
                try? store.remove(Self.stateFile)
                continue
            }
            if let queue = batch.queue {
                write(queue, name: Self.queueFile, store: store)
            }
            if let state = batch.state {
                write(state, name: Self.stateFile, store: store, merge: batch.merge)
            }
        }
    }

    private func readFromDisk() -> LastPlayedSnapshot? {
        guard let stored = try? store.load(StoredQueue.self, from: Self.queueFile),
            !stored.tracks.isEmpty
        else { return nil }
        let state = try? store.load(StoredState.self, from: Self.stateFile)
        let rawIndex = state?.index ?? stored.index ?? 0
        let clampedIndex = min(max(rawIndex, 0), stored.tracks.count - 1)
        let resolvedIndex: Int
        if let entryId = state?.currentEntryId?.trimmingCharacters(in: .whitespacesAndNewlines), !entryId.isEmpty {
            if stored.tracks[clampedIndex].queueEntryId == entryId {
                resolvedIndex = clampedIndex
            } else if let matched = stored.tracks.firstIndex(where: { $0.queueEntryId == entryId }) {
                resolvedIndex = matched
            } else {
                resolvedIndex = clampedIndex
            }
        } else {
            resolvedIndex = clampedIndex
        }
        let migrated = QueueWindowPlan.canonicalEntries(stored.tracks) { index, _ in "legacy-\(index)" }
        let position = state?.positionMs ?? stored.positionMs ?? 0
        return LastPlayedSnapshot(
            songs: migrated,
            index: resolvedIndex,
            positionMs: max(position, 0),
            currentEntryId: migrated[resolvedIndex].queueEntryId
        )
    }

    // MARK: Encoding

    private struct StoredQueue: Codable, Sendable {
        var tracks: [Song]
        /// Read only: snapshots written before the index and position moved to their own file.
        var index: Int?
        var positionMs: Int64?
    }

    private struct StoredState: Codable, Equatable, Sendable {
        var index: Int
        /// Nil keeps the position already on disk (a queue edit doesn't move the playhead).
        var positionMs: Int64?
        /// Identifies the exact occurrence when duplicate `videoId`s share the snapshot window.
        var currentEntryId: String?
    }

    private func encodeWindow(_ songs: [Song], index: Int) -> (StoredQueue, Int)? {
        guard !songs.isEmpty else { return nil }
        let safe = min(max(index, 0), songs.count - 1)
        let bounds = Self.window(size: songs.count, index: safe)
        return (StoredQueue(tracks: Array(songs[bounds])), safe - bounds.lowerBound)
    }

    private func write(_ queue: StoredQueue, name: String, store: JSONFileStore) {
        do {
            try store.save(queue, to: name)
        } catch {
            DebugLog.w("PlaybackQueue", "could not save the restart queue", error: error)
        }
    }

    private func write(_ state: StoredState, name: String, store: JSONFileStore, merge: Bool = false) {
        var state = state
        if merge, state.positionMs == nil {
            state.positionMs = (try? store.load(StoredState.self, from: name))?.positionMs
        }
        do {
            guard dirState.state.withLock({ [state] in $0.lastWrittenState != state }) else { return }
            try store.save(state, to: name)
            dirState.state.withLock { [state] in $0.lastWrittenState = state }
        } catch {
            DebugLog.w("PlaybackQueue", "could not save the restart position", error: error)
        }
    }

    private func currentHasQueue() -> Bool {
        if let known = dirState.state.withLock({ $0.hasQueue }) {
            return known
        }
        let exists = store.exists(Self.queueFile)
        dirState.state.withLock { pending in
            if pending.hasQueue == nil {
                pending.hasQueue = exists
            }
        }
        return exists
    }
}
