import BitChordCore
import Foundation
import Observation

extension NerdStats {

    // MARK: Publishing a measurement

    /// Publishes what the decoder is really being fed, for the stats line and the quality badge
    /// (Android's `PlaybackService.publishNerdStats`).
    ///
    /// Bitrate is the awkward one. A lossless stream gets the rate its samples decode to — a product
    /// of three measured figures, and the number a listener can compare between tracks. A lossy one
    /// gets the measured stream bitrate when there is one (the track's data rate, or the HLS
    /// variant's), then the rate the source declared, then the one the YouTube resolver picked. The
    /// source's figure comes ahead of YouTube's because a track can have both: one resolved through
    /// YouTube and upgraded mid-song has a stale ~160 sitting in ``pickedBitrateKbps(for:)``.
    /// Anything still unknown stays nil for the UI to omit.
    ///
    /// Pass nil `measured` while the item has not reported a format yet; the snapshot then carries
    /// only the claim and the source, and the badge stays in its "not measured" state.
    public func publish(measured: MeasuredAudioFormat?, mediaId: String?, sourceName: String?) {
        let declared = declaredFormat(for: mediaId)
        let mime = measured?.mimeType
        let losslessRate = Self.isLosslessMime(mime) ? measured?.pcmBitrateKbps : nil
        let bitrate =
            losslessRate
            ?? measured?.bitrateKbps.flatMap { $0 > 0 ? $0 : nil }
            ?? declared?.kbps
            ?? pickedBitrateKbps(for: mediaId)
        current = Snapshot(
            mimeType: mime,
            bitrateKbps: bitrate,
            sampleRateHz: measured?.sampleRateHz,
            channels: measured?.channels,
            bitDepth: measured?.bitDepth,
            claimed: declared,
            sourceName: sourceName
        )
    }

    /// Who is serving `mediaId` right now, for the pipeline dialog's "Source" row (Android's
    /// `PlaybackService.currentSourceName`). The first answer that applies wins:
    ///
    /// 1. a file on the device ("Local Storage");
    /// 2. an upgraded stream parked for this item's URI (``QualityUpgrade/forcedStream(_:)``);
    /// 3. the source recorded for exactly this id;
    /// 4. the source named by a `src:` key ("Unknown" for a config that no longer exists);
    /// 5. the source serving a substituted YouTube id (``StreamChoice``), "Module" if unnamed;
    /// 6. the `s=` config of a `bitchord://source` URI;
    /// 7. a source recorded against the unwrapped id;
    /// 8. "YouTube" for an 11-character video id or a `v=` URI; otherwise "Unknown".
    ///
    /// - Parameter configName: display name of a source config id (the Sources registry).
    public func sourceName(
        for mediaId: String?,
        playbackURI: String?,
        isLocalPlayback: Bool,
        qualityUpgrade: QualityUpgrade?,
        streamChoice: StreamChoice = .shared,
        configName: (String) -> String?
    ) -> String? {
        guard let id = mediaId else { return nil }
        if isLocalPlayback { return "Local Storage" }
        func named(_ configId: String?) -> String? {
            guard let configId, let name = configName(configId),
                !name.trimmingCharacters(in: .whitespaces).isEmpty
            else { return nil }
            return name
        }
        if let uri = playbackURI, let upgraded = qualityUpgrade?.forcedStream(uri),
            let name = named(upgraded.sourceConfigId)
        {
            return name
        }
        if let exact = exactSource(for: id), !exact.isEmpty { return exact }
        if let key = SourceTrackKey.parse(id) {
            return configName(key.configId) ?? "Unknown"
        }
        if let serving = streamChoice.stream(for: id) {
            if let name = named(serving.sourceConfigId) { return name }
            if streamChoice.isSubstitute(id) { return "Module" }
        }
        if let uri = playbackURI, PlaybackURI.isSourceURI(uri) {
            return named(PlaybackURI.queryValue(PlaybackURI.sourceConfigParameter, in: uri)) ?? "Unknown"
        }
        if let recorded = source(for: id), !recorded.isEmpty { return recorded }
        if id.count == 11
            || playbackURI.flatMap({ PlaybackURI.queryValue(PlaybackURI.videoIdParameter, in: $0) }) != nil
        {
            return "YouTube"
        }
        return "Unknown"
    }

    // MARK: Private

    /// Called with the lock held.
    func rememberSource(_ source: String, for id: String, in state: inout State) {
        if state.sources.count >= Self.maxRemembered { state.sources.removeAll() }
        state.sources[id] = source
    }

    func announce<Value>(_ keyPath: KeyPath<NerdStats, Value> & Sendable) {
        onMainThread { [self] in registrar.withMutation(of: self, keyPath: keyPath) {} }
    }
}
