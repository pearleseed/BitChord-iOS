import BitChordCore
import Foundation

/// Direct source search ordering, independent deadlines, per-source limits, and generation safety
/// for Songs search.
public enum SourceSearchOrder {
    /// Per-provider deadline for direct Songs search.
    public static let defaultTimeout: Duration = .seconds(4)
    /// Maximum rows kept from each non-YouTube source.
    public static let maxResultsPerSource = 12

    /// Orders `available` source IDs according to `ranked`, dropping IDs absent from `ranked`
    /// and preserving uniqueness.
    public static func orderedIDs(ranked: [String], available: [String]) -> [String] {
        let availableSet = Set(available)
        var seen = Set<String>()
        return ranked.filter { availableSet.contains($0) && seen.insert($0).inserted }
    }

    /// Searches one source under an independent `timeout` deadline, capping results at `limit` and
    /// ensuring non-YouTube tracks carry `src:<configId>::<trackId>` keys.
    public static func searchOne(
        source: MusicSource,
        query: String,
        tier: StreamRequest.Tier?,
        limit: Int = maxResultsPerSource,
        timeout: Duration = defaultTimeout
    ) async -> [Song] {
        await searchOneOutcome(source: source, query: query, tier: tier, limit: limit, timeout: timeout).songs
    }

    static func searchOneOutcome(
        source: MusicSource,
        query: String,
        tier: StreamRequest.Tier?,
        limit: Int = maxResultsPerSource,
        timeout: Duration = defaultTimeout
    ) async -> (songs: [Song], completed: Bool) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return ([], true) }

        enum Outcome: Sendable {
            case response(SourceSearchResponse)
            case failed
            case timedOut
            case cancelled
        }

        let once = OneShotContinuation<Outcome>()
        let work = Task {
            do {
                let response = try await source.searchDirect(trimmed, limit: limit, tier: tier)
                once.resume(returning: .response(response))
            } catch is CancellationError {
                once.resume(returning: .cancelled)
            } catch {
                SourcesLog.w("\(source.displayName): direct search failed — \(error.localizedDescription)")
                once.resume(returning: .failed)
            }
        }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            work.cancel()
            once.resume(returning: .timedOut)
        }
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.wait(continuation)
            }
        } onCancel: {
            work.cancel()
            timer.cancel()
            once.resume(returning: .cancelled)
        }
        timer.cancel()

        switch outcome {
        case .response(let response):
            var seen = Set<String>()
            var kept: [Song] = []
            kept.reserveCapacity(min(response.songs.count, limit))
            for var song in response.songs {
                if source.kind != .youtube, SourceRegistry.parseTrackKey(song.videoId) == nil {
                    song.videoId = SourceRegistry.trackKey(configId: source.configId, trackId: song.videoId)
                }
                if seen.insert(song.videoId).inserted {
                    kept.append(song)
                    if kept.count >= limit { break }
                }
            }
            return (kept, response.completed)
        case .failed:
            return ([], false)
        case .timedOut:
            SourcesLog.w("\(source.displayName): direct search timed out after \(timeout)")
            return ([], false)
        case .cancelled:
            return ([], false)
        }
    }
}

/// One non-YouTube source's direct search section.
public struct SourceSearchSection: Equatable, Sendable, Identifiable {
    public let id: String
    public var label: String
    public let songs: [Song]

    public init(id: String, label: String, songs: [Song]) {
        self.id = id
        self.label = label
        self.songs = songs
    }
}

/// Coordinates generation-safe direct search fan-out across eligible non-YouTube sources.
@MainActor
public final class SourceSearchSession {
    public private(set) var generation = 0
    public private(set) var activeQuery: String?
    public private(set) var resultsBySource: [String: SourceSearchSection] = [:]
    public private(set) var pendingSourceIDs: Set<String> = []
    public private(set) var completedSourceIDs: Set<String> = []
    public private(set) var rankedIDs: [String] = []
    public private(set) var hadIncomplete = false

    private var tasks: [String: Task<Void, Never>] = [:]
    private let timeout: Duration
    private let limit: Int

    public init(
        timeout: Duration = SourceSearchOrder.defaultTimeout,
        limit: Int = SourceSearchOrder.maxResultsPerSource
    ) {
        self.timeout = timeout
        self.limit = limit
    }

    public var isSearching: Bool { !pendingSourceIDs.isEmpty }

    /// Non-empty source sections ordered by configured rank.
    public var orderedSections: [SourceSearchSection] {
        let ids = SourceSearchOrder.orderedIDs(
            ranked: rankedIDs,
            available: resultsBySource.values.filter { !$0.songs.isEmpty }.map(\.id))
        return ids.compactMap { resultsBySource[$0] }
    }

    public func start(
        query: String,
        registry: SourceRegistry,
        request: StreamRequest,
        onChange: @escaping @MainActor () -> Void
    ) {
        start(
            query: query,
            sources: registry.activeForPlayback(request),
            tier: request.tier,
            onChange: onChange)
    }

    public func start(
        query: String,
        sources: [MusicSource],
        tier: StreamRequest.Tier?,
        onChange: @escaping @MainActor () -> Void
    ) {
        generation += 1
        let expectedGeneration = generation
        cancelTasks()
        resultsBySource = [:]
        completedSourceIDs = []
        hadIncomplete = false
        rankedIDs = sources.map(\.configId)

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            activeQuery = nil
            pendingSourceIDs = []
            onChange()
            return
        }

        activeQuery = trimmed
        let searchable = sources.filter { $0.kind != .youtube }
        launch(searchable, query: trimmed, tier: tier, generation: expectedGeneration, onChange: onChange)
    }

    /// Restores cached source sections for `query` without issuing new provider requests.
    public func seed(query: String, sources: [MusicSource], sections: [SourceSearchSection]) {
        generation += 1
        cancelTasks()
        activeQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        rankedIDs = sources.map(\.configId)
        let eligibleIDs = Set(sources.filter { $0.kind != .youtube }.map(\.configId))
        resultsBySource = Dictionary(
            uniqueKeysWithValues: sections.filter { eligibleIDs.contains($0.id) && !$0.songs.isEmpty }.map {
                ($0.id, $0)
            })
        completedSourceIDs = eligibleIDs
        pendingSourceIDs = []
        hadIncomplete = false
    }

    /// Re-evaluates eligible sources mid-search (or after network/quality/config changes),
    /// cancelling stale generations and pruning newly ineligible results.
    public func updateEligibility(
        sources: [MusicSource],
        tier: StreamRequest.Tier?,
        forceRestartIDs: Set<String> = [],
        onChange: @escaping @MainActor () -> Void
    ) {
        guard let query = activeQuery, !query.isEmpty else { return }
        generation += 1
        let expectedGeneration = generation
        cancelTasks()
        rankedIDs = sources.map(\.configId)

        let searchable = sources.filter { $0.kind != .youtube }
        let labelByID = Dictionary(
            searchable.map { ($0.configId, $0.displayName) }, uniquingKeysWith: { first, _ in first })
        let eligibleIDs = Set(searchable.map(\.configId))

        resultsBySource = resultsBySource.reduce(into: [:]) { kept, entry in
            guard eligibleIDs.contains(entry.key), !forceRestartIDs.contains(entry.key) else { return }
            var section = entry.value
            if let label = labelByID[entry.key] { section.label = label }
            kept[entry.key] = section
        }
        completedSourceIDs = completedSourceIDs.intersection(eligibleIDs).subtracting(forceRestartIDs)
        hadIncomplete = false

        let toSearch = searchable.filter { !completedSourceIDs.contains($0.configId) }
        launch(toSearch, query: query, tier: tier, generation: expectedGeneration, onChange: onChange)
    }

    public func cancel() {
        generation += 1
        cancelTasks()
        activeQuery = nil
        resultsBySource = [:]
        completedSourceIDs = []
        pendingSourceIDs = []
        hadIncomplete = false
        rankedIDs = []
    }

    private func launch(
        _ sources: [MusicSource],
        query: String,
        tier: StreamRequest.Tier?,
        generation expectedGeneration: Int,
        onChange: @escaping @MainActor () -> Void
    ) {
        pendingSourceIDs = Set(sources.map(\.configId))
        guard !sources.isEmpty else {
            onChange()
            return
        }
        for source in sources {
            let configId = source.configId
            let label = source.displayName
            let timeout = self.timeout
            let limit = self.limit
            tasks[configId] = Task { @MainActor [weak self] in
                let outcome = await SourceSearchOrder.searchOneOutcome(
                    source: source, query: query, tier: tier, limit: limit, timeout: timeout)
                guard let self, self.generation == expectedGeneration, !Task.isCancelled else { return }
                self.tasks.removeValue(forKey: configId)
                self.pendingSourceIDs.remove(configId)
                if outcome.completed {
                    self.completedSourceIDs.insert(configId)
                } else {
                    self.hadIncomplete = true
                }
                if !outcome.songs.isEmpty {
                    self.resultsBySource[configId] = SourceSearchSection(
                        id: configId, label: label, songs: outcome.songs)
                }
                onChange()
            }
        }
        onChange()
    }

    private func cancelTasks() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
    }
}
