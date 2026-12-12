import BitChordCore
import PlaybackPolicy
import Sources

/// Sources' `upgradeFor` behind PlaybackPolicy's search protocol.
///
/// `upgradeFor` applies its own worth-swapping bar against the floor the policy hands over (as
/// Android's `lookAgain` passes `waiting.playing`), and the policy's own verdict is applied to the
/// answer as well.
final class SourceUpgradeSearch: QualityUpgradeSearching, @unchecked Sendable {
    private let resolver: SourceResolver
    private let registry: SourceRegistry
    private let request: @Sendable () -> StreamRequest

    init(resolver: SourceResolver, registry: SourceRegistry, request: @escaping @Sendable () -> StreamRequest) {
        self.resolver = resolver
        self.registry = registry
        self.request = request
    }

    func clearCompletedAnswers() async {
        await registry.clearCompletedTrackCalls()
    }

    var canSubstituteForYouTube: Bool { resolver.canSubstituteForYouTube(request()) }

    func hasUpgradeSource(excluding servedBy: String?) -> Bool {
        resolver.hasUpgradeSource(request(), excluding: servedBy)
    }

    func isEligibleUpgrade(_ stream: ResolvedStream) -> Bool {
        guard let id = stream.sourceConfigId, let kind = stream.origin.sourceKind, kind != .youtube else { return true }
        guard let config = registry.config(id) else { return false }
        return config.enabled && config.isComplete && request().permits(config.kind)
    }

    func sourceURL(for id: String) -> String? { registry.config(id)?.baseUrl }

    @MainActor var availableSourceURLs: [String: String] {
        Dictionary(
            SourceRegistry.enabledConfigs(registry.configs).filter { $0.kind != .youtube }
                .map { ($0.id, $0.baseUrl) }, uniquingKeysWith: { first, _ in first })
    }

    /// The sources' lookup for `videoId` that lost the start's race to YouTube and is still running:
    /// the second look takes its answer before searching again (Android `DirectSourceGate.startedOnYouTube`).
    func lookupStillRunning(for videoId: String) -> Task<ResolvedStream?, Never>? {
        resolver.takeStillLooking(videoId)
    }

    func findUpgrade(
        for target: QualityUpgrade.Target,
        playing format: StreamFormat?,
        excluding servedBy: String?,
        isWorthSwapping: @escaping @Sendable (ResolvedStream) -> Bool
    ) async throws -> ResolvedStream? {
        let matcherTarget = TrackMatcher.Target(
            target.title, target.artist, durationSec: target.durationSec, album: target.album,
            isExplicit: target.isExplicit, isVideo: target.isVideo)
        guard
            let found = try await resolver.upgradeFor(
                matcherTarget, playing: format, servedBy: servedBy, request: request())
        else { return nil }
        return isWorthSwapping(found) ? found : nil
    }
}
