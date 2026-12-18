import CryptoKit
import Foundation

/// The lyrics last found for each track, kept on disk so repeat plays and offline playback resolve
/// immediately without network requests when cached.
public actor LyricsDiskStore {
    /// How many tracks are kept; the oldest go first.
    static let limit = 3_000

    private let directory: URL
    private var savesSincePrune = 0

    public init(directory: URL) {
        self.directory = directory
    }

    /// `Application Support/BitChord/Lyrics`, kept out of device backups: everything in it can be
    /// fetched again.
    public static var standard: LyricsDiskStore {
        LyricsDiskStore(
            directory: URL.applicationSupportDirectory.appending(path: "BitChord", directoryHint: .isDirectory)
                .appending(path: "Lyrics", directoryHint: .isDirectory))
    }

    /// Bumped when the saved shape changes; old v1 files lacking `attribution` still decode cleanly.
    private static let version = 2

    private struct Saved: Codable {
        var version: Int
        var source: String
        var lines: [LyricLine]
        var attribution: LyricsAttribution?
    }

    /// A digest of the id: no two ids share a file, and no id can name a path outside the directory.
    private func file(for videoId: String) -> URL? {
        guard !videoId.isEmpty else { return nil }
        let name = SHA256.hash(data: Data(videoId.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: name + ".json")
    }

    public func save(_ result: LyricsResult, for videoId: String) {
        guard result.source.allowsExport, let file = file(for: videoId),
            let data = try? JSONEncoder().encode(
                Saved(
                    version: Self.version,
                    source: result.source.rawValue,
                    lines: result.lines,
                    attribution: result.attribution
                ))
        else { return }
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var folder = directory
            try? folder.setResourceValues(values)
        }
        try? data.write(to: file, options: .atomic)
        savesSincePrune += 1
        if savesSincePrune >= 50 {
            savesSincePrune = 0
            prune()
        }
    }

    public func load(_ videoId: String) -> LyricsResult? {
        guard let file = file(for: videoId), let data = try? Data(contentsOf: file),
            let saved = try? JSONDecoder().decode(Saved.self, from: data),
            saved.version == Self.version || saved.version == 1,
            let source = LyricsSource(rawValue: saved.source), source.allowsExport, !saved.lines.isEmpty
        else { return nil }
        return LyricsResult(source: source, lines: saved.lines, attribution: saved.attribution)
    }

    func prune() {
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        guard files.count > Self.limit else { return }
        let dated = files.map {
            (
                $0,
                (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            )
        }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.limit) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
