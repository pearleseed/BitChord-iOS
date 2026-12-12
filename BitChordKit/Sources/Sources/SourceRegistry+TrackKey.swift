import BitChordCore
import Foundation
import Observation

extension SourceRegistry {

    // MARK: Track identity

    /// A source-backed track's id as it travels through the queue, packed into ``Song/videoId`` —
    /// the app's media id everywhere — rather than beside it, where every place that forgot a second
    /// field would silently treat the track as YouTube's.
    public nonisolated static func trackKey(configId: String, trackId: String) -> String {
        "\(trackKeyPrefix)\(configId)\(trackKeySeparator)\(trackId)"
    }

    /// The `(configId, trackId)` inside a ``trackKey(configId:trackId:)``, or nil for a YouTube id.
    /// The first separator splits, so track ids may themselves contain `::`.
    public nonisolated static func parseTrackKey(_ key: String) -> (configId: String, trackId: String)? {
        guard key.hasPrefix(trackKeyPrefix) else { return nil }
        let body = key.dropFirst(trackKeyPrefix.count)
        guard let cut = body.range(of: trackKeySeparator), cut.lowerBound > body.startIndex else { return nil }
        return (String(body[..<cut.lowerBound]), String(body[cut.upperBound...]))
    }

    /// `bitchord://source?s=…&t=…` for a source-backed track (the same URI PlaybackPolicy's
    /// `PlaybackURI.source` builds, minus the match tail).
    public nonisolated static func trackURI(configId: String, trackId: String) -> String {
        var components = URLComponents()
        components.scheme = "bitchord"
        components.host = "source"
        components.queryItems = [URLQueryItem(name: "s", value: configId), URLQueryItem(name: "t", value: trackId)]
        return components.string ?? "bitchord://source"
    }
}

/// The outcome of the editor's Test/Save.
public struct SourceCheck: Hashable, Sendable {
    /// What the URL was identified as; nil when it couldn't be.
    public var config: SourceConfig?
    public var health: SourceHealth?
    /// The status line to show.
    public var message: String
    public var isGood: Bool
    public var saved: Bool
}

/// Where the source list lives: one JSON file, written atomically, file-protected until first
/// unlock and excluded from backups (it can hold a private addon token).
public struct SourceConfigStore: Sendable {
    public struct Contents: Codable, Hashable, Sendable {
        public var sources: [SourceConfig]
        /// The one-shot migration marker: existing users must opt in to JioSaavn again.
        public var jioSaavnOptInV1: Bool

        public init(sources: [SourceConfig] = [], jioSaavnOptInV1: Bool = false) {
            self.sources = sources
            self.jioSaavnOptInV1 = jioSaavnOptInV1
        }

        /// One entry at a time: an entry naming a kind this build no longer has must not take every
        /// other entry — the user's working addon among them — down with it.
        public init(from decoder: Decoder) throws {
            let codingContainer = try decoder.container(keyedBy: AnyCodingKey.self)
            let entries =
                (try? codingContainer.decodeIfPresent(
                    [LossyElement<SourceConfig>].self, forKey: AnyCodingKey("sources"))) ?? []
            let dropped = entries.filter { $0.value == nil }.count
            if dropped > 0 { SourcesLog.w("dropping \(dropped) unreadable stored source(s)") }
            sources = entries.compactMap(\.value)
            jioSaavnOptInV1 = codingContainer.lenientBool("jioSaavnOptInV1") ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var codingContainer = encoder.container(keyedBy: AnyCodingKey.self)
            try codingContainer.encode(sources, forKey: AnyCodingKey("sources"))
            try codingContainer.encode(jioSaavnOptInV1, forKey: AnyCodingKey("jioSaavnOptInV1"))
        }
    }

    public let store: JSONFileStore
    public static let fileName = "sources.json"

    public init(store: JSONFileStore) {
        self.store = store
    }

    public static var standard: SourceConfigStore {
        SourceConfigStore(store: .applicationSupport("Sources", excludedFromBackup: true))
    }

    /// What is stored; nil when nothing is yet. Throws a `DecodingError` when the file is corrupt
    /// and any other error when it exists but can't be read, which a caller must not mistake for a
    /// first run.
    public func load() throws -> Contents? {
        try store.load(Contents.self, from: Self.fileName)
    }

    public func save(_ contents: Contents) {
        do {
            let data = try JSONFileStore.makeEncoder().encode(contents)
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
                options.insert(.completeFileProtectionUntilFirstUserAuthentication)
            #endif
            try data.write(to: store.url(for: Self.fileName), options: options)
        } catch {
            SourcesLog.e("could not save sources", error: error)
        }
    }
}
