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

/// Analysis results kept on disk, so a track is measured once and stays measured.
///
/// ## Why this exists
///
/// In memory only, every app start threw away everything and every track had to earn its result
/// again — from audio that may no longer be on disk to earn it from, at the cost of a decode plus
/// two model inferences that have to finish *before* the transition that wants them. Neither
/// applies to a result already computed. The audio is a means to the numbers, and the numbers are
/// small.
///
/// ## Shape
///
/// One JSON file per track in an injectable directory, named by track id rather than written into
/// a single index, so a write cannot corrupt anything but its own entry and a prune is a file
/// delete. Coordinates are seconds on the track's own timeline, identical across renditions of the
/// same recording. Only fields the planner reads are stored, and the curves are rounded to
/// milliseconds: they are the bulk of the payload and nothing downstream can tell the difference.
public final class AutomixAnalysisStore: Sendable {
    private static let logger = BitChordLogging.logger("Automix")

    /// Bump whenever a stored number starts being computed differently. Entries from an older
    /// schema are ignored rather than migrated: a re-analysis costs seconds, and a beat grid
    /// interpreted under the wrong assumptions is silently wrong for the life of the file.
    static let schemaVersion = 2

    /// A few thousand tracks' worth, at tens of kilobytes each.
    static let defaultMaxEntries = 2_000

    /// `Application Support/smart_analysis`, the iOS counterpart of Android's `filesDir/smart_analysis`.
    public static var defaultDirectory: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("smart_analysis", isDirectory: true)
    }

    public static let databaseFileName = "analysis.sqlite3"
    private static let maxKnownCacheEntries = 4_096

    public let directory: URL
    private let maxEntries: Int

    /// Track ids known to have no entry, so a track analysed in neither this session nor a previous
    /// one does not hit SQLite on every tick. Bounded and cleared on writes.
    private let known = OSAllocatedUnfairLock(initialState: [String: Bool]())
    private let databaseLock = OSAllocatedUnfairLock<SQLiteSyncDatabase?>(initialState: nil)
    private let sequenceLock = OSAllocatedUnfairLock<Int64>(initialState: 0)

    public init(directory: URL = AutomixAnalysisStore.defaultDirectory) {
        self.directory = directory
        self.maxEntries = Self.defaultMaxEntries
    }

    init(directory: URL, maxEntries: Int) {
        self.directory = directory
        self.maxEntries = maxEntries
    }

    private var databaseURL: URL {
        directory.appendingPathComponent(Self.databaseFileName)
    }

    private func openDatabase(createIfMissing: Bool = true) -> SQLiteSyncDatabase? {
        if let existing = databaseLock.withLock({ $0 }) { return existing }
        if !createIfMissing && !FileManager.default.fileExists(atPath: databaseURL.path) {
            return nil
        }
        let migration = """
            CREATE TABLE IF NOT EXISTS track_analysis (
                track_id TEXT PRIMARY KEY,
                schema_version INTEGER NOT NULL,
                payload BLOB NOT NULL,
                updated_at REAL NOT NULL,
                seq INTEGER NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_track_analysis_lru
                ON track_analysis(updated_at DESC, seq DESC);
            """
        guard let db = try? SQLiteSyncDatabase(url: databaseURL, excludeFromBackup: true, migrations: [migration])
        else { return nil }
        databaseLock.withLock { if $0 == nil { $0 = db } }
        return databaseLock.withLock { $0 } ?? db
    }

    /// Reads `trackId`'s stored analysis, or nil when there isn't one.
    public func load(_ trackId: String) -> TrackAnalysis? {
        if trackId.isBlank { return nil }
        let knownAbsent = known.withLock { $0[trackId] == false }
        if knownAbsent { return nil }

        // Check for a legacy per-track JSON file first so pre-SQLite entries migrate transparently
        // on demand and unreadable/outdated files are discarded just as before.
        let legacyFile = fileURL(for: trackId)
        if FileManager.default.fileExists(atPath: legacyFile.path) {
            do {
                let stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: legacyFile))
                guard stored.version == Self.schemaVersion else {
                    throw CocoaError(
                        .fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "schema \(stored.version)"])
                }
                let analysis = stored.toAnalysis(trackId: trackId)
                let migratedURL = legacyFile.appendingPathExtension("migrated")
                if let db = openDatabase(createIfMissing: true),
                    let payload = try? JSONEncoder().encode(stored)
                {
                    let seq = nextSequence()
                    let mtime =
                        (try? legacyFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate?
                            .timeIntervalSince1970) ?? Date().timeIntervalSince1970
                    try? db.transaction { conn in
                        try conn.execute(
                            """
                            INSERT OR REPLACE INTO track_analysis
                                (track_id, schema_version, payload, updated_at, seq)
                            VALUES (?, ?, ?, ?, ?)
                            """,
                            bindings: [
                                .text(trackId),
                                .integer(Int64(Self.schemaVersion)),
                                .blob(payload),
                                .real(mtime),
                                .integer(seq)
                            ]
                        )
                        try Self.pruneLocked(conn: conn, maxEntries: self.maxEntries)
                    }
                    if !FileManager.default.fileExists(atPath: migratedURL.path) {
                        try? FileManager.default.moveItem(at: legacyFile, to: migratedURL)
                    }
                }
                setKnown(trackId, true)
                return analysis
            } catch {
                Self.logger.warning(
                    """
                    Discarding unreadable analysis for \(trackId, privacy: .private):\
                     \(error.localizedDescription, privacy: .private)
                    """
                )
                try? FileManager.default.removeItem(at: legacyFile)
                setKnown(trackId, false)
                return nil
            }
        }

        guard let db = openDatabase(createIfMissing: false) else {
            setKnown(trackId, false)
            return nil
        }

        let row: (Int, Data)? =
            (try? db.query(
                "SELECT schema_version, payload FROM track_analysis WHERE track_id = ? LIMIT 1",
                bindings: [.text(trackId)]
            ) { ($0.int(0), $0.data(1)) })?.first

        guard let (version, data) = row else {
            setKnown(trackId, false)
            return nil
        }

        do {
            guard version == Self.schemaVersion else {
                throw CocoaError(
                    .fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "schema \(version)"])
            }
            let stored = try JSONDecoder().decode(Stored.self, from: data)
            guard stored.version == Self.schemaVersion else {
                throw CocoaError(
                    .fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "schema \(stored.version)"])
            }
            setKnown(trackId, true)
            return stored.toAnalysis(trackId: trackId)
        } catch {
            Self.logger.warning(
                """
                Discarding unreadable analysis for \(trackId, privacy: .private):\
                 \(error.localizedDescription, privacy: .private)
                """
            )
            try? db.execute("DELETE FROM track_analysis WHERE track_id = ?", bindings: [.text(trackId)])
            setKnown(trackId, false)
            return nil
        }
    }

    /// Stores `analysis`. Silently does nothing for a result with no usable tempo: a failure is
    /// cheap to rediscover and worth rediscovering, since the reason for it is usually missing
    /// bytes rather than the track itself.
    public func save(_ trackId: String, _ analysis: TrackAnalysis) {
        if trackId.isBlank || !analysis.isUsable { return }
        guard let db = openDatabase(createIfMissing: true) else { return }
        do {
            let data = try JSONEncoder().encode(Stored(analysis))
            let seq = nextSequence()
            let now = Date().timeIntervalSince1970
            try db.transaction { conn in
                try conn.execute(
                    """
                    INSERT OR REPLACE INTO track_analysis
                        (track_id, schema_version, payload, updated_at, seq)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                    bindings: [
                        .text(trackId),
                        .integer(Int64(Self.schemaVersion)),
                        .blob(data),
                        .real(now),
                        .integer(seq)
                    ]
                )
                try Self.pruneLocked(conn: conn, maxEntries: self.maxEntries)
            }
            setKnown(trackId, true)
        } catch {
            Self.logger.warning(
                """
                Could not store analysis for \(trackId, privacy: .private):\
                 \(error.localizedDescription, privacy: .private)
                """
            )
        }
    }

    private func nextSequence() -> Int64 {
        sequenceLock.withLock { value in
            value += 1
            return value
        }
    }

    /// Keeps SQLite analysis entries under the entry cap, oldest first.
    private static func pruneLocked(conn: SQLiteConnection, maxEntries: Int) throws {
        guard maxEntries > 0 else {
            try conn.execute("DELETE FROM track_analysis")
            return
        }
        try conn.execute(
            """
            DELETE FROM track_analysis
            WHERE track_id NOT IN (
                SELECT track_id FROM track_analysis
                ORDER BY updated_at DESC, seq DESC
                LIMIT ?
            )
            """,
            bindings: [.integer(Int64(maxEntries))]
        )
    }

    private func setKnown(_ trackId: String, _ present: Bool) {
        known.withLock { cache in
            if cache.count >= Self.maxKnownCacheEntries, cache[trackId] == nil {
                cache.removeAll(keepingCapacity: true)
            }
            cache[trackId] = present
        }
    }

    /// Hashed rather than used raw: a track id is not guaranteed to be a legal filename. The same
    /// name Android gives it (Java's `String.hashCode` as unsigned, then the UTF-16 length), so the
    /// scheme is deterministic across launches, which Swift's own seeded `hashValue` is not.
    func fileURL(for trackId: String) -> URL {
        directory.appendingPathComponent(Self.fileName(for: trackId))
    }

    static func fileName(for trackId: String) -> String {
        var hash: Int32 = 0
        for unit in trackId.utf16 { hash = hash &* 31 &+ Int32(unit) }
        return "\(UInt32(bitPattern: hash))_\(trackId.utf16.count).json"
    }

    /// Milliseconds is finer than anything downstream distinguishes.
    static func round(_ value: Double) -> Double {
        value.isFinite ? (value * 1000).rounded() / 1000 : 0
    }

    /// The persisted subset, kept separate from ``TrackAnalysis`` so that adding a field to the
    /// in-memory type is not silently a schema change. Missing keys read as their defaults and
    /// unknown keys are ignored; ``version`` is compared explicitly.
    struct Stored: Codable, Equatable {
        var version = AutomixAnalysisStore.schemaVersion
        var duration = 0.0
        var bpm = 0.0
        var beatInterval = 0.0
        var beatConfidence = 0.0
        var firstBeat = 0.0
        var downbeats: [Double] = []
        var phraseBoundaries: [Double] = []
        var key = ""
        var keyConfidence = 0.0
        var audibleStartTime: Double?
        var pickupTime: Double?
        var introEndTime = 0.0
        var outroStartTime = 0.0
        var contentEndTime = 0.0
        var mixInTime = 0.0
        var mixOutTime = 0.0
        var mixInCandidates: [StoredCue] = []
        var mixOutCandidates: [StoredCue] = []
        var energyCurve: [StoredEnergy] = []
        var lowEnergyCurve: [StoredEnergy] = []
        var vocalActivityMask: [Double] = []
        var vocalProbability = 0.0

        init(_ analysis: TrackAnalysis) {
            duration = analysis.duration
            bpm = analysis.bpm
            beatInterval = analysis.beatInterval
            beatConfidence = analysis.beatConfidence
            firstBeat = analysis.firstBeat
            downbeats = analysis.downbeats.map(AutomixAnalysisStore.round)
            phraseBoundaries = analysis.phraseBoundaries.map(AutomixAnalysisStore.round)
            key = analysis.key
            keyConfidence = analysis.keyConfidence
            audibleStartTime = analysis.audibleStartTime
            pickupTime = analysis.pickupTime
            introEndTime = analysis.introEndTime
            outroStartTime = analysis.outroStartTime
            contentEndTime = analysis.contentEndTime
            mixInTime = analysis.mixInTime
            mixOutTime = analysis.mixOutTime
            mixInCandidates = analysis.mixInCandidates.map(StoredCue.init)
            mixOutCandidates = analysis.mixOutCandidates.map(StoredCue.init)
            energyCurve = analysis.energyCurve.map(StoredEnergy.init)
            lowEnergyCurve = analysis.lowEnergyCurve.map(StoredEnergy.init)
            vocalActivityMask = analysis.vocalActivityMask.map(AutomixAnalysisStore.round)
            vocalProbability = analysis.vocalProbability
        }

        init(from decoder: Decoder) throws {
            let codingContainer = try decoder.container(keyedBy: CodingKeys.self)
            version =
                try codingContainer.decodeIfPresent(Int.self, forKey: .version) ?? AutomixAnalysisStore.schemaVersion
            duration = try codingContainer.decodeIfPresent(Double.self, forKey: .duration) ?? 0
            bpm = try codingContainer.decodeIfPresent(Double.self, forKey: .bpm) ?? 0
            beatInterval = try codingContainer.decodeIfPresent(Double.self, forKey: .beatInterval) ?? 0
            beatConfidence = try codingContainer.decodeIfPresent(Double.self, forKey: .beatConfidence) ?? 0
            firstBeat = try codingContainer.decodeIfPresent(Double.self, forKey: .firstBeat) ?? 0
            downbeats = try codingContainer.decodeIfPresent([Double].self, forKey: .downbeats) ?? []
            phraseBoundaries = try codingContainer.decodeIfPresent([Double].self, forKey: .phraseBoundaries) ?? []
            key = try codingContainer.decodeIfPresent(String.self, forKey: .key) ?? ""
            keyConfidence = try codingContainer.decodeIfPresent(Double.self, forKey: .keyConfidence) ?? 0
            audibleStartTime = try codingContainer.decodeIfPresent(Double.self, forKey: .audibleStartTime)
            pickupTime = try codingContainer.decodeIfPresent(Double.self, forKey: .pickupTime)
            introEndTime = try codingContainer.decodeIfPresent(Double.self, forKey: .introEndTime) ?? 0
            outroStartTime = try codingContainer.decodeIfPresent(Double.self, forKey: .outroStartTime) ?? 0
            contentEndTime = try codingContainer.decodeIfPresent(Double.self, forKey: .contentEndTime) ?? 0
            mixInTime = try codingContainer.decodeIfPresent(Double.self, forKey: .mixInTime) ?? 0
            mixOutTime = try codingContainer.decodeIfPresent(Double.self, forKey: .mixOutTime) ?? 0
            mixInCandidates = try codingContainer.decodeIfPresent([StoredCue].self, forKey: .mixInCandidates) ?? []
            mixOutCandidates = try codingContainer.decodeIfPresent([StoredCue].self, forKey: .mixOutCandidates) ?? []
            energyCurve = try codingContainer.decodeIfPresent([StoredEnergy].self, forKey: .energyCurve) ?? []
            lowEnergyCurve = try codingContainer.decodeIfPresent([StoredEnergy].self, forKey: .lowEnergyCurve) ?? []
            vocalActivityMask = try codingContainer.decodeIfPresent([Double].self, forKey: .vocalActivityMask) ?? []
            vocalProbability = try codingContainer.decodeIfPresent(Double.self, forKey: .vocalProbability) ?? 0
        }

        func toAnalysis(trackId: String) -> TrackAnalysis {
            TrackAnalysis(
                status: TrackAnalysis.statusReady,
                trackId: trackId,
                duration: duration,
                bpm: bpm,
                beatInterval: beatInterval,
                beatConfidence: beatConfidence,
                downbeats: downbeats,
                phraseBoundaries: phraseBoundaries,
                firstBeat: firstBeat,
                key: key,
                keyConfidence: keyConfidence,
                audibleStartTime: audibleStartTime,
                pickupTime: pickupTime,
                introEndTime: introEndTime,
                contentEndTime: contentEndTime,
                outroStartTime: outroStartTime,
                mixInTime: mixInTime,
                mixOutTime: mixOutTime,
                mixInCandidates: mixInCandidates.map(\.cue),
                mixOutCandidates: mixOutCandidates.map(\.cue),
                energyCurve: energyCurve.map(\.sample),
                lowEnergyCurve: lowEnergyCurve.map(\.sample),
                vocalActivityMask: vocalActivityMask,
                vocalProbability: vocalProbability
            )
        }
    }

    struct StoredCue: Codable, Equatable {
        var time: Double
        var score: Double
        var type: String

        init(_ cue: MixCandidate) {
            time = AutomixAnalysisStore.round(cue.time)
            score = AutomixAnalysisStore.round(cue.score)
            type = cue.type
        }

        var cue: MixCandidate { MixCandidate(time: time, score: score, type: type) }
    }

    struct StoredEnergy: Codable, Equatable {
        var time: Double
        var energy: Double

        init(_ sample: EnergySample) {
            time = AutomixAnalysisStore.round(sample.time)
            energy = AutomixAnalysisStore.round(sample.energy)
        }

        var sample: EnergySample { EnergySample(time: time, energy: energy) }
    }
}
