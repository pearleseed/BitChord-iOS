import BitChordCore
import Foundation

/// Occurrence-keyed undo helpers and token representation for personal queue edits.
///
/// Restores removed entries by their immutable ``Song/queueEntryId`` and pre-edit timeline
/// positions rather than ``Song/videoId``, so duplicate occurrences stay distinct across tiers and
/// repeat cycles.
public enum QueueUndo {
    /// One removed queue entry together with its pre-edit position.
    public struct Entry: Hashable, Sendable {
        public var index: Int
        public var song: Song

        public var tier: QueueTier { song.queueTier }
        public var entryId: String? { song.queueEntryId }

        public init(index: Int, song: Song) {
            self.index = index
            self.song = song
        }
    }

    /// Which user edit created the undo token.
    public enum Action: Hashable, Sendable {
        case remove
        case clearUserQueue
        case clearHistory
    }

    /// Inserts `removed` back into `current` at `index` (clamped), keyed by exact occurrence ID.
    ///
    /// Returns `current` unchanged when `removed` is already present so an occurrence cannot be
    /// duplicated.
    public static func restore(current: [String], removed: String, at index: Int) -> [String] {
        guard !current.contains(removed) else { return current }
        var updated = current
        let target = min(max(index, 0), updated.count)
        updated.insert(removed, at: target)
        return updated
    }

    /// Restores removed ``Song`` occurrences into `current`, preserving exact ``Song/queueEntryId``
    /// and ``Song/queueTier`` values and keeping the active entry current without restarting it.
    static func restore(
        current: [Song],
        currentIndex: Int,
        token: QueueUndoToken
    ) -> (songs: [Song], currentIndex: Int) {
        var timeline = current
        let activeEntryId = timeline.indices.contains(currentIndex) ? timeline[currentIndex].queueEntryId : nil

        for entry in token.entries.sorted(by: { $0.index < $1.index }) {
            let entryId = entry.song.queueEntryId
            if let entryId, timeline.contains(where: { $0.queueEntryId == entryId }) {
                continue
            }
            let currentIdx =
                activeEntryId.flatMap { id in
                    timeline.firstIndex { $0.queueEntryId == id }
                } ?? 0
            let rawTarget = min(max(entry.index, 0), timeline.count)
            let target: Int
            if timeline.isEmpty || activeEntryId == nil {
                target = rawTarget
            } else if entry.index > token.previousCurrentIndex {
                target = min(max(rawTarget, currentIdx + 1), timeline.count)
            } else if entry.index < token.previousCurrentIndex {
                target = min(rawTarget, currentIdx)
            } else {
                target = rawTarget
            }
            timeline.insert(entry.song, at: target)
        }

        let resolvedCurrentIndex: Int
        if let activeEntryId, let match = timeline.firstIndex(where: { $0.queueEntryId == activeEntryId }) {
            resolvedCurrentIndex = match
        } else {
            resolvedCurrentIndex = timeline.isEmpty ? 0 : min(max(token.previousCurrentIndex, 0), timeline.count - 1)
        }
        return (timeline, resolvedCurrentIndex)
    }
}

/// One-shot undo token for the latest personal-queue removal or clear action.
public struct QueueUndoToken: Hashable, Sendable, Identifiable {
    public let id: UUID
    public let action: QueueUndo.Action
    public let entries: [QueueUndo.Entry]
    public let previousCurrentIndex: Int
    public let previousCurrentEntryId: String?
    public let revision: UInt64

    public var count: Int { entries.count }
    public var entryIds: [String] { entries.compactMap(\.entryId) }

    public init(
        id: UUID = UUID(),
        action: QueueUndo.Action,
        entries: [QueueUndo.Entry],
        previousCurrentIndex: Int,
        previousCurrentEntryId: String?,
        revision: UInt64
    ) {
        self.id = id
        self.action = action
        self.entries = entries
        self.previousCurrentIndex = previousCurrentIndex
        self.previousCurrentEntryId = previousCurrentEntryId
        self.revision = revision
    }
}
