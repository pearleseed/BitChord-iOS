import BitChordCore
import Foundation
import Observation

// Ports data/sources/SourceRegistry.kt. Android kept the list in EncryptedSharedPreferences; here it
// is a JSON file (``SourceConfigStore``), file-protected and excluded from backups, since an addon
// URL can carry a private token in its path.

/// The user's sources, tried in the order ``SourceKind/rank`` declares: their own addons first (in
/// the order they dragged them into), then JioSaavn, then YouTube Music.
///
/// YouTube is seeded on first run and can be neither deleted nor switched off: nothing else supplies
/// a home feed, radio or related tracks, and a YouTube-queued track whose substitutes all miss still
/// falls back to it. JioSaavn is present but off until the user accepts its catalogue-matching risk.
///
/// UI state (``configs``) is main-actor; the resolver reads the same state from any thread through
/// the nonisolated accessors (``active()``, ``instance(_:)``…), which see a locked snapshot.
@MainActor
@Observable
public final class SourceRegistry {
    /// Every configured source, enabled or not, in stored (priority) order.
    public private(set) var configs: [SourceConfig] = []

    @ObservationIgnored nonisolated let environment: SourceEnvironment
    @ObservationIgnored let store: SourceConfigStore?
    @ObservationIgnored private let factory: @Sendable (SourceConfig, SourceEnvironment) -> MusicSource
    @ObservationIgnored nonisolated private let snapshot = LockedBox(Snapshot())
    /// False when the stored file exists but could not be read (a transient filesystem error, or
    /// file protection before the first unlock). Nothing is written then: the seeded list would
    /// replace every source the user configured, addon tokens included.
    @ObservationIgnored private var storeIsReadable = true

    /// Loads the stored list (seeding the built-in kinds and running the one-time JioSaavn opt-in
    /// migration). `store` nil keeps everything in memory (tests, previews).
    public init(
        store: SourceConfigStore? = .standard,
        environment: SourceEnvironment,
        factory: (@Sendable (SourceConfig, SourceEnvironment) -> MusicSource)? = nil
    ) {
        self.store = store
        self.environment = environment
        self.factory = factory ?? { config, environment in SourceRegistry.build(config, environment) }
        var loaded = SourceConfigStore.Contents()
        do {
            loaded = try store?.load() ?? loaded
        } catch is DecodingError {
            // Not recoverable by this build, so starting over from the built-ins is the repair.
            SourcesLog.w("stored sources are corrupt; starting from the built-ins")
        } catch {
            SourcesLog.w("stored sources unreadable; keeping the file untouched this session", error: error)
            storeIsReadable = false
        }
        let after = Self.sourcesForInit(loaded.sources, forceJioSaavnOff: !loaded.jioSaavnOptInV1)
        publish(after, persist: false)
        // Written in one go with the marker: a process dying between recording the marker and the
        // disabled source would otherwise let the next launch silently restore the old on state.
        if storeIsReadable, after != loaded.sources || !loaded.jioSaavnOptInV1 {
            store?.save(.init(sources: after, jioSaavnOptInV1: true))
        }
    }

    private nonisolated static let builtInKinds: [SourceKind] = [.jioSaavn, .youtube]

    nonisolated static let trackKeyPrefix = "src:"
    nonisolated static let trackKeySeparator = "::"

}

extension SourceRegistry {

    private struct Snapshot {
        var configs: [SourceConfig] = []
        var instances: [String: MusicSource] = [:]
    }

    /// Built-in seeding and one-time migrations, pure for tests.
    ///
    /// `forceJioSaavnOff` is true exactly once per install (the first run of this version): existing
    /// users must opt in again; after that a deliberate "on" stays on.
    public nonisolated static func sourcesForInit(_ stored: [SourceConfig], forceJioSaavnOff: Bool) -> [SourceConfig] {
        // Seeded rather than persisted-on-first-write, so a new built-in kind reaches existing
        // installs too. SourceConfig's default is the policy: JioSaavn off, YouTube on.
        let seeded =
            stored + builtInKinds.filter { kind in !stored.contains { $0.kind == kind } }.map { SourceConfig(kind: $0) }
        // The retired built-in module is removed; a custom module the user entered is kept.
        return seeded.filter { $0.kind != .module }.map { config in
            var config = config
            if config.kind == .youtube, !config.enabled { config.enabled = true }
            if config.kind == .jioSaavn, forceJioSaavnOff { config.enabled = false }
            return config
        }
    }

    // MARK: Reading (any thread)

    /// The enabled sources, sorted by rank (stable, so addons keep their stored order). The user's
    /// standing choice and the current output and access policy apply to every lookup.
    public nonisolated func active(download: Bool = false) -> [MusicSource] {
        let current = snapshot.value
        return Self.enabledConfigs(current.configs)
            .filter { $0.kind != .addon || $0.addonPolicy.permits(environment, download: download) }
            .enumerated()
            .sorted {
                $0.element.kind.rank != $1.element.kind.rank
                    ? $0.element.kind.rank < $1.element.kind.rank : $0.offset < $1.offset
            }
            .compactMap { current.instances[$0.element.id] }
    }

    /// The common eligibility gate for playback and download walks.
    public nonisolated static func enabledConfigs(_ configs: [SourceConfig]) -> [SourceConfig] {
        configs.filter { $0.enabled && $0.isComplete }
    }

    /// ``active()``, minus the kinds the connection's ceiling doesn't pay for (the request's
    /// `permittedSources`, from ``AudioQuality/permits(_:)``). Every path that starts a *stream*
    /// asks this. Downloads use their own permission filter.
    public nonisolated func activeForPlayback(_ request: StreamRequest) -> [MusicSource] {
        active().filter { request.permits($0.kind) }
    }

    public nonisolated func outputBlocked(_ config: SourceConfig) -> Bool {
        config.addonPolicy.checkValidLossless && environment.verifiedLosslessOutput() != true
    }

    public nonisolated func isGated(_ config: SourceConfig) -> Bool {
        config.addonPolicy.accessDenied || outputBlocked(config)
    }

    public nonisolated func instance(_ configId: String) -> MusicSource? {
        snapshot.value.instances[configId]
    }

    public nonisolated func config(_ configId: String) -> SourceConfig? {
        snapshot.value.configs.first { $0.id == configId }
    }

    /// Drops completed addon answers for an explicit quality retry: an addon whose upstream was
    /// briefly down can say so as HTTP 200 with no rows, and "Upgrade quality" means "ask again now".
    public nonisolated func clearCompletedTrackCalls() async {
        for source in snapshot.value.instances.values {
            await source.clearCompletedTrackCalls()
        }
    }

    // MARK: Editing

    public func add(_ config: SourceConfig) {
        publish(configs + [Self.tidied(config)])
    }

    public func update(_ config: SourceConfig) {
        let tidied = Self.tidied(config)
        publish(configs.map { $0.id == tidied.id ? tidied : $0 })
    }

    /// Removes a user-added source. The built-in kinds can't be removed.
    public func remove(_ configId: String) {
        guard let target = configs.first(where: { $0.id == configId }), !Self.builtInKinds.contains(target.kind) else {
            return
        }
        publish(configs.filter { $0.id != configId })
    }

    /// Turns one source on or off. YouTube silently ignores "off": a switch that can't honour its
    /// own off position is worse than no switch, so the screen shouldn't offer one.
    public func setEnabled(_ configId: String, _ enabled: Bool) {
        if !enabled, configs.first(where: { $0.id == configId })?.kind == .youtube { return }
        publish(
            configs.map { config in
                guard config.id == configId else { return config }
                var changed = config
                changed.enabled = enabled
                return changed
            })
    }

    /// Puts the user-added sources in `orderedIds`, the order they will be asked in. The stored
    /// list *is* the priority (``active()`` sorts stably by rank), so there is no rank field to
    /// drift. Unknown ids are dropped and forgotten ones appended, so a list that moved under the
    /// drag reorders what it can; everything else keeps its place.
    public func reorderAddons(_ orderedIds: [String]) {
        let addons = configs.filter { $0.kind.isUserAdded }
        guard addons.count >= 2 else { return }
        let byId = Dictionary(addons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var moved: [SourceConfig] = []
        for id in orderedIds {
            if let config = byId[id], !moved.contains(where: { $0.id == id }) { moved.append(config) }
        }
        let missed = addons.filter { config in !moved.contains { $0.id == config.id } }
        let reordered = moved + missed
        guard reordered.map(\.id) != addons.map(\.id) else { return }
        publish(reordered + configs.filter { !$0.kind.isUserAdded })
    }

    /// The URL as stored, not as typed: an addon's root and its `manifest.json` are one server.
    public nonisolated static func normalizedAddonBase(_ rawUrl: String) -> String {
        AddonClient.normalizeBase(rawUrl)
    }

    private static func tidied(_ config: SourceConfig) -> SourceConfig {
        guard config.kind == .addon else { return config }
        var tidied = config
        tidied.baseUrl = AddonClient.normalizeBase(config.baseUrl)
        return tidied
    }

    private func publish(_ next: [SourceConfig], persist: Bool = true) {
        configs = next
        // Rebuilt against the previous map so an untouched source keeps its warm instance.
        let previous = snapshot.value.instances
        var instances: [String: MusicSource] = [:]
        for config in next {
            if let existing = previous[config.id], existing.config == config {
                instances[config.id] = existing
            } else {
                var context = environment
                context.metadataChanged = { [weak self] policy, options, quality in
                    await self?.record(policy: policy, qualityOptions: options, quality: quality, for: config)
                }
                instances[config.id] = factory(config, context)
            }
        }
        snapshot.value = Snapshot(configs: next, instances: instances)
        // Whatever the rebuild left behind is told so: an edited or removed addon holds a manifest,
        // answers and stream URLs describing the server it used to point at.
        for (id, old) in previous where instances[id] !== old {
            old.release()
        }
        if persist, storeIsReadable { store?.save(.init(sources: next, jioSaavnOptInV1: true)) }
    }

    private func record(
        policy: AddonPolicy,
        qualityOptions: [AddonQualityOption],
        quality: String?,
        for original: SourceConfig
    ) {
        guard let index = configs.firstIndex(where: { $0.id == original.id && $0.baseUrl == original.baseUrl }) else {
            return
        }
        var updated = configs[index]
        updated.addonPolicy = policy
        updated.qualityOptions = qualityOptions
        if let saved = updated.quality {
            updated.quality = AddonQualityChoice.selection(
                saved: saved, offered: qualityOptions.map(\.value))
        } else {
            updated.quality = quality
        }
        guard updated != configs[index] else { return }
        configs[index] = updated
        // Keep the client which just read this manifest, including its in-flight calls.
        snapshot.value = Snapshot(configs: configs, instances: snapshot.value.instances)
        if storeIsReadable { store?.save(.init(sources: configs, jioSaavnOptInV1: true)) }
    }

    // MARK: Identifying a pasted URL

    /// Works out what is at `url` and returns a config that speaks to it, or throws a refusal
    /// saying what was found instead. The kind is detected, not chosen: an addon's root, its
    /// `manifest.json`, or a module index all end here. `existing` keeps an edited source's id and
    /// on/off state.
    ///
    /// iOS difference (PORTING Q4): a module index is accepted only when editing a source that is
    /// already a custom module. Legacy configs keep running; new ones can't be added.
    public nonisolated func identify(
        _ url: String, editing existing: SourceConfig? = nil
    ) async throws -> SourceConfig {
        if let known = duplicateOf(AddonClient.normalizeBase(url)) {
            if known.addonPolicy.accessDenied { throw AddonError.accessDenied }
            if outputBlocked(known) { throw AddonError.outputRequired }
        }
        let environment = environment
        let detected = try await SourceFormats.identify(
            url, session: environment.session,
            atmosWanted: {
                await environment.atmosWanted()
            })
        switch detected {
        case .addon(let manifest, let baseUrl):
            var config = existing ?? SourceConfig(kind: .addon)
            config.kind = .addon
            config.baseUrl = baseUrl
            config.label = manifest.displayName
            config.addonPolicy = manifest.policy
            config.qualityOptions = manifest.qualityOptions
            if let saved = config.quality {
                config.quality = AddonQualityChoice.selection(
                    saved: saved, offered: manifest.qualityOptions.map(\.value))
            }
            return config
        case .moduleIndex(_, let indexUrl):
            guard var config = existing, config.kind == .customModule else {
                throw AddonError.rejected(
                    """
                    That is a module index. Module sources are no longer supported — existing ones keep\
                     working, but new ones can't be added. Ask for an addon link instead.
                    """
                )
            }
            // The index URL itself, not a base: a module index is the document.
            config.baseUrl = indexUrl
            return config
        case .unsupported(let reason):
            throw AddonError.rejected(reason)
        }
    }

    /// The configured source already pointing at `url`, compared after normalisation: an addon's root
    /// and its manifest, a trailing slash, a differently-cased host are all one source. The path is
    /// not case-folded — it can carry a token. `exceptId` is the source being edited.
    public nonisolated func duplicateOf(_ url: String, exceptId: String? = nil) -> SourceConfig? {
        let wanted = Self.canonicalUrl(url)
        guard !wanted.isEmpty else { return nil }
        return snapshot.value.configs.first { $0.id != exceptId && Self.canonicalUrl($0.baseUrl) == wanted }
    }

    nonisolated static func canonicalUrl(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailing("/")
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = components.host?.lowercased(), !host.isEmpty
        else {
            return trimmed
        }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = components.port.map { $0 == defaultPort ? "" : ":\($0)" } ?? ""
        let path = components.percentEncodedPath.trimmingTrailing("/")
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(path)\(query)"
    }

    /// Health-checks a config that hasn't been saved — the editor's Test button. Built fresh: the
    /// stored instance would report on the old address, which is what the user is correcting.
    public nonisolated func probeCandidate(_ config: SourceConfig) async -> SourceHealth {
        await checkedCandidate(config).health
    }

    /// A probe may learn stricter permissions than the initial identification request.
    public nonisolated func checkedCandidate(_ config: SourceConfig) async -> (
        config: SourceConfig, health: SourceHealth
    ) {
        if outputBlocked(config) { return (config, .rejected(AddonError.outputRequired.localizedDescription)) }
        let source = factory(config, environment)
        defer { source.release() }
        let health = await source.health()
        return ((source as? AddonSource)?.config ?? config, health)
    }

    /// Test and Save ask the same question: identify, refuse a duplicate, then probe. `save` stores
    /// a success — even when the probe was unhappy, since a server that is asleep is still worth
    /// keeping, while a URL nothing can be made of is not.
    public func check(_ url: String, editing existing: SourceConfig? = nil, save: Bool) async -> SourceCheck {
        var found: SourceConfig
        do {
            found = try await identify(url, editing: existing)
        } catch {
            return SourceCheck(
                config: nil, health: nil, message: error.localizedDescription, isGood: false, saved: false)
        }
        if let duplicate = duplicateOf(found.baseUrl, exceptId: existing?.id) {
            return SourceCheck(
                config: found, health: nil, message: "\(duplicate.displayName) is already added", isGood: false,
                saved: false)
        }
        let checked = await checkedCandidate(found)
        found = checked.config
        let health = checked.health
        guard !Task.isCancelled, existing.map({ config($0.id) != nil }) ?? true else {
            return SourceCheck(config: nil, health: nil, message: "", isGood: false, saved: false)
        }
        if let duplicate = duplicateOf(found.baseUrl, exceptId: existing?.id) {
            return SourceCheck(
                config: found, health: nil, message: "\(duplicate.displayName) is already added", isGood: false,
                saved: false)
        }
        let message: String
        switch health {
        case .available(let detail):
            message = (["Connected", found.kind.label] + [detail].compactMap { $0 }).joined(separator: " · ")
        case .rejected(let reason), .unreachable(let reason): message = reason
        }
        if save {
            if existing == nil { add(found) } else { update(found) }
        }
        return SourceCheck(config: found, health: health, message: message, isGood: health.isOk, saved: save)
    }

    /// Probes every configured server-backed source, for the Sources screen's status lines, and
    /// stores an addon's own name as its label when it publishes one (settles after one pass).
    public func refreshHealth() async -> [String: SourceHealth] {
        var results: [String: SourceHealth] = [:]
        for config in configs where config.kind.needsServer && config.isComplete {
            guard let source = instance(config.id) else { continue }
            guard !isGated(config) else { continue }
            await (source as? AddonSource)?.refreshManifest()
            let health = await source.health()
            let named = await (source as? AddonSource)?.manifestName()
            guard !Task.isCancelled, instance(config.id) === source else { continue }
            results[config.id] = health
            if let named, let current = self.configs.first(where: { $0.id == config.id }), named != current.label {
                var renamed = current
                renamed.label = named
                update(renamed)
            }
        }
        return results
    }

    /// Refreshes manifest metadata (policy and offered quality choices) for one non-gated add-on.
    public func refreshAddonMetadata(_ configId: String) async {
        guard let config = config(configId), config.kind == .addon, config.isComplete, !isGated(config) else {
            return
        }
        guard let source = instance(configId) as? AddonSource else { return }
        await source.refreshManifest()
        _ = await source.manifestName()
    }

    nonisolated static func build(_ config: SourceConfig, _ environment: SourceEnvironment) -> MusicSource {
        switch config.kind {
        case .addon:
            return AddonSource(config: config, environment: environment)
        case .customModule, .module:
            // Same protocol, same implementation — the kinds differ only in rank.
            return ModuleSource(config: config, environment: environment)
        case .jioSaavn:
            return JioSaavnSource(config: config, service: JioSaavnService(session: environment.session))
        case .youtube:
            return YouTubeSource(config: config, search: environment.youTubeSearch, streams: environment.youTubeStreams)
        }
    }
}
