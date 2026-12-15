import BitChordCore
import Foundation

// Ports data/stats/ListeningStats.kt: what this device has listened to, kept on this device.
//
// ## Aggregates, not an event log
//
// The obvious shape for listening history is a row per play, summed up when something asks. It is
// also the shape that grows without bound on a phone nobody is going to garbage-collect. So the
// addition happens on the way in: a track's total is a counter that goes up while it plays, and
// reading the Replay is a merge of a handful of already finished sums. The cost is what any
// aggregate costs — the raw plays are gone, so a question nobody thought of in advance cannot be
// answered later. Every question Replay asks is here.
//
// ## One file per month
//
// Buckets are calendar months in the device's own time zone, one JSON file each, under
// Application Support/BitChord/Replay/Listening. That is what makes "this year" and "all time"
// the same operation on different numbers of files. A month is also the granularity below which
// nothing on the Replay page asks a question; days are still counted, as a total per day inside
// the bucket, which is enough for "your biggest day" without a file per day to get there.
//
// ## Storage: JSON files, not SQLite
//
// A full bucket is capped at 600 tracks and 400 artists/albums each — well under a hundred
// kilobytes — and at most 36 are kept. The only reads are "load whole month" and "list months",
// the only writes are whole-month rewrites every few samples. SQLite would add a schema, a query
// planner and a migration story for a workload that is a dozen small JSON files; Core's
// `JSONFileStore` (atomic write-to-temp-then-rename, so a kill mid-write leaves the previous
// month rather than a truncated one) is the whole persistence story.
//
// ## Threading
//
// All methods are synchronous and serialized on an internal lock; call them off the main thread.
// `record` never touches the disk — `flush` writes the dirty months — and `summary` flushes first
// so the page agrees with what has just been playing.

/// The sink `ReplayListeningRecorder` writes through. `ReplayListeningStats` conforms; tests use a spy.
public protocol ReplayListeningSink: AnyObject, Sendable {
    func replayRecord(_ song: Song, playedMs: Int64, countsAsPlay: Bool, at timestamp: Date)
    func replayFlush()
}

public final class ReplayListeningStats: ReplayListeningSink, @unchecked Sendable {
    /// How far down the artist chart a page opening sends lookups for.
    public static let artistsToResolve = 15
    /// Three years, which is longer than "all time" means to most people.
    public static let keepMonths = 36
    /// Per-month caps: generous enough that nobody reaches them by listening, tight enough that a
    /// bucket stays well under a hundred kilobytes. Eviction is by time played, not recency — a
    /// track heard once in passing is the first thing out, and it was never going to appear on any
    /// page this data exists to draw.
    public static let maxTracks = 600
    public static let maxNames = 400

    let store: JSONFileStore
    let facts: (any ReplayArtistFactsReading)?
    let peers: PeerListeningStore?
    let now: () -> Date
    let calendar: Calendar
    let lock = NSLock()
    var open: [String: OpenBucket] = [:]
    var dirty: Set<String> = []
    var version: Int64 = 0
    var cached: Cached?

    /// - `store`: where `YYYY-MM.json` buckets live. Tests point this at a temporary directory.
    /// - `facts`: artist pictures/pages/genres. Nil in tests that don't cover them.
    /// - `peers`: synced peer devices' buckets, merged on read only (never folded into `store`).
    /// - `now`/`calendar`: the clock and time zone. Tests fix both for determinism. Only the time
    ///   zone is taken: months, days and hours are Gregorian like Android's java.time, so a
    ///   Buddhist or Persian calendar device still writes `2026-10.json` and restores the other
    ///   platform's backups.
    public init(
        store: JSONFileStore,
        facts: (any ReplayArtistFactsReading)? = nil,
        peers: PeerListeningStore? = nil,
        now: @escaping () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.store = store
        self.facts = facts
        self.peers = peers
        self.now = now
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        self.calendar = gregorian
        moveOffsetYearMonths()
    }

}

extension ReplayListeningStats {

    public static func standardListeningStore() -> JSONFileStore {
        .applicationSupport("Replay/Listening")
    }

    final class OpenBucket {
        let key: String
        var tracks: [String: ReplayTrackEntry] = [:]
        var artists: [String: ReplayNameEntry] = [:]
        var albums: [String: ReplayNameEntry] = [:]
        var hours: [Int64] = Array(repeating: 0, count: 24)
        var days: [Int: Int64] = [:]
        var dayTracks: [Int: [String: Int64]] = [:]
        /// The month's file was there but couldn't be read, so this holds only the plays since.
        /// The file is read again, and these merged into it, before anything is written over it.
        var unread = false

        init(key: String) { self.key = key }

        init(key: String, stored: ReplayStoredBucket) {
            self.key = key
            for entry in stored.tracks { tracks[entry.id] = entry }
            // Re-keyed on the lead artist, so entries a previous build filed under a whole credit
            // fold into the person on read instead of sitting beside them forever. Two entries
            // that now share a key add together rather than overwriting — `associateByTo` would
            // silently drop one of their totals.
            for entry in stored.artists {
                var copy = entry
                copy.name = replayLeadArtist(of: entry.name) ?? entry.name
                let key = copy.name.lowercased()
                if var existing = artists[key] {
                    existing.absorb(copy)
                    artists[key] = existing
                } else {
                    artists[key] = copy
                }
            }
            for entry in stored.albums {
                let key = replayAlbumKey(name: entry.name, artist: entry.sub ?? "")
                if var existing = albums[key] {
                    existing.absorb(entry)
                    albums[key] = existing
                } else {
                    albums[key] = entry
                }
            }
            hours = (0..<24).map { $0 < stored.hours.count ? stored.hours[$0] : 0 }
            days = stored.days
            dayTracks = stored.dayTracks ?? [:]
        }

        /// Adds `other`'s totals into this month.
        func absorb(_ other: OpenBucket) {
            for (id, entry) in other.tracks {
                if var existing = tracks[id] {
                    existing.absorb(entry)
                    tracks[id] = existing
                } else {
                    tracks[id] = entry
                }
            }
            for (key, entry) in other.artists {
                if var existing = artists[key] {
                    existing.absorb(entry)
                    artists[key] = existing
                } else {
                    artists[key] = entry
                }
            }
            for (key, entry) in other.albums {
                if var existing = albums[key] {
                    existing.absorb(entry)
                    albums[key] = existing
                } else {
                    albums[key] = entry
                }
            }
            for hour in hours.indices { hours[hour] += other.hours[hour] }
            for (day, milliseconds) in other.days { days[day, default: 0] += milliseconds }
            for (day, tracksById) in other.dayTracks {
                var existing = dayTracks[day] ?? [:]
                for (id, milliseconds) in tracksById {
                    existing[id, default: 0] += milliseconds
                }
                dayTracks[day] = existing
            }
        }

        func snapshot() -> ReplayStoredBucket {
            ReplayStoredBucket(
                month: key,
                tracks: Array(tracks.values),
                // `key` is written for readers and exports, never read back (see ReplayNameEntry).
                artists: artists.map { key, entry in
                    var copy = entry
                    copy.key = key
                    return copy
                },
                albums: albums.map { key, entry in
                    var copy = entry
                    copy.key = key
                    return copy
                },
                hours: hours, days: days,
                dayTracks: dayTracks.isEmpty ? nil : dayTracks
            )
        }
    }

    struct Cached {
        var period: ReplayPeriod
        var version: Int64
        var facts: Int
        var day: String
        var summary: ReplaySummary
    }

    /// Months a Buddhist, Japanese or Republic of China calendar device filed under its own year
    /// (`2569-10.json`) before months were pinned to Gregorian: they counted under All time but
    /// dropped out of This month and This year. Renamed once at launch, merged into the Gregorian
    /// month's file when there already is one. A name that is not clearly one of those is left alone.
    private func moveOffsetYearMonths() {
        for name in (try? store.fileNames()) ?? [] {
            guard let month = ReplayMonth(fileName: name), let year = Self.gregorianYear(ofOffsetYear: month.year),
                let moved: ReplayStoredBucket = try? store.load(ReplayStoredBucket.self, from: name)
            else { continue }
            let key = ReplayMonth(year: year, month: month.month).key
            var merged = OpenBucket(key: key, stored: moved)
            // A twin that exists but can't be read is left alone and this file waits for the next
            // launch: saving `moved` by itself would overwrite that month on disk.
            do {
                if let existing = try store.load(ReplayStoredBucket.self, from: "\(key).json") {
                    merged = OpenBucket(key: key, stored: existing)
                    merged.absorb(OpenBucket(key: key, stored: moved))
                }
            } catch { continue }
            // Written before the old file goes, so a failed write leaves it to be tried again.
            guard (try? store.save(merged.snapshot(), to: "\(key).json")) != nil else { continue }
            try? store.remove(name)
        }
    }

    /// The Gregorian year a file year belongs to, or nil for one that is Gregorian already.
    /// Buddhist years run 543 ahead; Japanese ones are Reiwa years (1 is 2019); Republic of China
    /// years run 1911 behind. The ranges don't overlap, and none holds a real Gregorian month.
    private static func gregorianYear(ofOffsetYear year: Int) -> Int? {
        switch year {
        case 2400...2799: return year - 543
        case 100...199: return year + 1911
        case 1...99: return year + 2018
        default: return nil
        }
    }

    public static func standard(
        facts: (any ReplayArtistFactsReading)? = nil,
        peers: PeerListeningStore? = .standard(),
        calendar: Calendar = .current
    ) -> ReplayListeningStats {
        ReplayListeningStats(store: standardListeningStore(), facts: facts, peers: peers, calendar: calendar)
    }
}
