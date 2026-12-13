import BitChordCore
import Downloads
import Foundation
import NetworkLibrary
import Observation
import PlaybackQueue
import Sources

/// Occurrence-keyed queue selection, destination compatibility partitioning, and batch save logic
/// (ports QueuePlaylistPicker.kt and QueueScreenUndo.kt).
enum QueueSelection {
    /// Per-destination track counts reported after saving a queue selection.
    struct DestinationCounts: Equatable, Sendable {
        var added = 0
        var skipped = 0
        var failed = 0

        static func + (lhs: DestinationCounts, rhs: DestinationCounts) -> DestinationCounts {
            DestinationCounts(
                added: lhs.added + rhs.added,
                skipped: lhs.skipped + rhs.skipped,
                failed: lhs.failed + rhs.failed
            )
        }
    }

    /// Separate save outcome counts for on-device offline playlists and online YouTube playlists.
    struct BatchSaveSummary: Equatable, Sendable {
        var local: DestinationCounts?
        var online: DestinationCounts?

        var noticeText: String {
            var parts: [String] = []
            if let local {
                parts.append(L10n.playlistDestinationLocalSummary(local.added, local.skipped, local.failed))
            }
            if let online {
                parts.append(L10n.playlistDestinationOnlineSummary(online.added, online.skipped, online.failed))
            }
            return parts.joined(separator: "\n")
        }
    }

    /// Selected songs partitioned by destination eligibility while retaining queue order within each.
    struct Partition: Equatable, Sendable {
        var ordered: [Song]
        var online: [Song]
        var local: [Song]

        var onlineIncompatibleCount: Int { ordered.count - online.count }
        var localIncompatibleCount: Int { ordered.count - local.count }
    }

    struct OnlineAddPlan: Equatable, Sendable {
        var toAdd: [Song]
        var skippedCount: Int
    }

    struct LocalAddPlan: Equatable, Sendable {
        var toAddIDs: [String]
        var skippedCount: Int
    }

    /// Preserves `queue` order for occurrence IDs present in `checked`.
    static func orderedSelection(queue: [String], checked: [String]) -> [String] {
        orderedSelection(queue: queue, checked: Set(checked))
    }

    static func orderedSelection(queue: [String], checked: Set<String>) -> [String] {
        queue.filter { checked.contains($0) }
    }

    /// Stable occurrence key for `row` (`queueEntryId` first, falling back to `QueueRow.id` so
    /// duplicate `videoId`s remain distinct).
    static func occurrenceID(for row: QueueRow) -> String {
        row.song.queueEntryId ?? row.id
    }

    /// All visible rows in playback/running order across sections.
    static func orderedRows(in sections: QueueSections) -> [QueueRow] {
        var rows: [QueueRow] = []
        rows.reserveCapacity(
            sections.history.count + (sections.nowPlaying == nil ? 0 : 1) + sections.user.count
                + sections.context.count + sections.autoplay.count
        )
        rows.append(contentsOf: sections.history)
        if let now = sections.nowPlaying { rows.append(now) }
        rows.append(contentsOf: sections.user)
        rows.append(contentsOf: sections.context)
        rows.append(contentsOf: sections.autoplay)
        return rows
    }

    /// Selected rows from `sections` in playback order.
    static func orderedSelectedRows(in sections: QueueSections, checked: Set<String>) -> [QueueRow] {
        orderedRows(in: sections).filter { checked.contains(occurrenceID(for: $0)) }
    }

    /// True when `song` is an online YouTube catalogue row eligible for YouTube playlists.
    static func isOnlineCompatible(_ song: Song) -> Bool {
        guard song.localUri == nil, song.localPath == nil else { return false }
        let id = song.videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty,
            !LocalBrowseID.isLocal(id),
            !id.hasPrefix("file:"),
            !id.hasPrefix("ipod-library:"),
            !SmbConfig.isSmbId(id),
            !WebDavConfig.isWebDavId(id),
            SourceRegistry.parseTrackKey(id) == nil
        else { return false }
        return true
    }

    /// True when `song` is an on-device file or downloaded track eligible for offline playlists.
    static func isLocalCompatible(_ song: Song, isDownloaded: (String) -> Bool = { _ in false }) -> Bool {
        let isFileURL = song.localUri.flatMap(URL.init(string:))?.isFileURL == true
        let hasLocalPath = song.localPath.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        return isFileURL || hasLocalPath || LocalMusicImporter.isImportedID(song.videoId) || isDownloaded(song.videoId)
    }

    /// Splits `songs` into YouTube-compatible and local-compatible rows while retaining queue order.
    static func partition(_ songs: [Song], isDownloaded: (String) -> Bool = { _ in false }) -> Partition {
        Partition(
            ordered: songs,
            online: songs.filter { isOnlineCompatible($0) },
            local: songs.filter { isLocalCompatible($0, isDownloaded: isDownloaded) }
        )
    }

    /// Filters `songs` in queue order for one online playlist, counting incompatible, duplicate, and
    /// already-present rows as skipped.
    static func planOnlineAdd(songs: [Song], existingVideoIDs: Set<String>) -> OnlineAddPlan {
        var seenBatch = Set<String>()
        var toAdd: [Song] = []
        var skipped = 0
        for song in songs {
            guard isOnlineCompatible(song) else {
                skipped += 1
                continue
            }
            guard !existingVideoIDs.contains(song.videoId), seenBatch.insert(song.videoId).inserted else {
                skipped += 1
                continue
            }
            toAdd.append(song)
        }
        return OnlineAddPlan(toAdd: toAdd, skippedCount: skipped)
    }

    /// Filters `songs` in queue order for one local offline playlist, honoring file alias IDs and
    /// counting incompatible, duplicate, and already-present rows as skipped.
    static func planLocalAdd(
        songs: [Song],
        existingTrackIDs: Set<String>,
        isDownloaded: (String) -> Bool,
        trackIDs: (Song) -> [String]
    ) -> LocalAddPlan {
        var seenBatch = Set<String>()
        var toAddIDs: [String] = []
        var skipped = 0
        for song in songs {
            guard isLocalCompatible(song, isDownloaded: isDownloaded) else {
                skipped += 1
                continue
            }
            let aliases = trackIDs(song)
            if aliases.contains(where: { existingTrackIDs.contains($0) || seenBatch.contains($0) }) {
                skipped += 1
                continue
            }
            seenBatch.formUnion(aliases)
            toAddIDs.append(song.videoId)
        }
        return LocalAddPlan(toAddIDs: toAddIDs, skippedCount: skipped)
    }

    /// Saves compatible tracks in queue order to each picked local offline playlist.
    @MainActor
    static func saveToLocalPlaylists(
        songs: [Song],
        playlists: [LocalPlaylist],
        store: LocalPlaylistStore,
        isDownloaded: (String) -> Bool,
        trackIDs: (Song) -> [String]
    ) -> DestinationCounts? {
        guard !playlists.isEmpty else { return nil }
        var total = DestinationCounts()
        for playlist in playlists {
            guard !Task.isCancelled else { return total }
            guard let live = store.playlist(id: playlist.id) else {
                let plan = planLocalAdd(
                    songs: songs, existingTrackIDs: [], isDownloaded: isDownloaded, trackIDs: trackIDs)
                total.skipped += plan.skippedCount
                total.failed += plan.toAddIDs.count
                continue
            }
            let plan = planLocalAdd(
                songs: songs,
                existingTrackIDs: Set(live.trackIDs),
                isDownloaded: isDownloaded,
                trackIDs: trackIDs
            )
            if plan.toAddIDs.isEmpty {
                total.skipped += plan.skippedCount
                continue
            }
            let added = store.addTracks(plan.toAddIDs, to: live.id)
            total.added += added
            total.skipped += plan.skippedCount
            if added < plan.toAddIDs.count {
                total.failed += plan.toAddIDs.count - added
            }
        }
        return total
    }

    /// Saves `songs` in queue order to the picked online and/or local playlists, returning separate
    /// outcome counts per destination kind. Does not touch any store when cancelled before writing.
    @MainActor
    static func save(
        songs: [Song],
        toOnlinePlaylists onlinePlaylists: [UserPlaylist],
        localPlaylists: [LocalPlaylist],
        collectionsStore: CollectionsStore,
        localPlaylistStore: LocalPlaylistStore,
        isDownloaded: (String) -> Bool,
        trackIDs: (Song) -> [String]
    ) async -> BatchSaveSummary {
        guard !Task.isCancelled, !songs.isEmpty else { return BatchSaveSummary() }
        var summary = BatchSaveSummary()
        if !onlinePlaylists.isEmpty {
            summary.online = await collectionsStore.addQueueSongs(songs, to: onlinePlaylists)
        }
        guard !Task.isCancelled else { return summary }
        if !localPlaylists.isEmpty {
            summary.local = saveToLocalPlaylists(
                songs: songs,
                playlists: localPlaylists,
                store: localPlaylistStore,
                isDownloaded: isDownloaded,
                trackIDs: trackIDs
            )
        }
        return summary
    }
}

/// Multi-selection state for `QueuePanel`, keyed by queue occurrence ID (`queueEntryId` / `QueueRow.id`).
@MainActor
@Observable
final class QueueSelectionState {
    private(set) var isSelecting = false
    private(set) var checkedIDs: Set<String> = []

    func enter() {
        isSelecting = true
        checkedIDs = []
    }

    func cancel() {
        isSelecting = false
        checkedIDs = []
    }

    func done() {
        isSelecting = false
        checkedIDs = []
    }

    func isSelected(_ row: QueueRow) -> Bool {
        checkedIDs.contains(QueueSelection.occurrenceID(for: row))
    }

    func toggle(_ row: QueueRow) {
        let id = QueueSelection.occurrenceID(for: row)
        if checkedIDs.contains(id) {
            checkedIDs.remove(id)
        } else {
            checkedIDs.insert(id)
        }
    }

    func selectAll(in sections: QueueSections) {
        checkedIDs = Set(QueueSelection.orderedRows(in: sections).map(QueueSelection.occurrenceID(for:)))
    }

    func orderedRows(in sections: QueueSections) -> [QueueRow] {
        QueueSelection.orderedSelectedRows(in: sections, checked: checkedIDs)
    }

    func reconcile(with sections: QueueSections) {
        guard isSelecting else { return }
        let liveIDs = Set(QueueSelection.orderedRows(in: sections).map(QueueSelection.occurrenceID(for:)))
        if liveIDs.isEmpty {
            cancel()
        } else {
            checkedIDs.formIntersection(liveIDs)
        }
    }
}
