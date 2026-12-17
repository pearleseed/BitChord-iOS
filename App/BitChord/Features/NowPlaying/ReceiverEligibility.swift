import BitChordCore
import Foundation
import NetworkLibrary
import Observation
import Sources

/// T49: Evaluates whether a track's resolved stream can be handed to an external Google Cast
/// receiver without leaking local-only files, network shares, private uploads, or HTTP credentials.
///
/// Kept isolated and disabled by default (`featureEnabled == false`) alongside T02's system
/// `AudioOutputSheet` / `AVRoutePickerView` routing while hardware Cast receivers and licensing
/// remain out of scope.
enum ReceiverEligibility {
    static let featureEnabled = false

    enum RejectionReason: Equatable, Sendable {
        case localFile
        case networkShare
        case privateUpload
        case requiresHeaders
        case customResourceLoader
        case unsupportedScheme
        case unsupportedMediaType
        case expiredStream
        case missingStream
    }

    struct Evaluation: Equatable, Sendable {
        let isEligible: Bool
        let reason: RejectionReason?
    }

    static func sendable(local: Bool, requiresHeaders: Bool) -> Bool {
        !local && !requiresHeaders
    }

    static func evaluate(
        song: Song,
        stream: ResolvedStream?,
        savedFile: SavedAudioFile? = nil,
        now: Date = Date()
    ) -> Evaluation {
        let isShare = isNetworkShare(song, stream: stream)
        // `RemoteSong.build` stores `smb://` and WebDAV `https://` URLs in `Song.localUri`, so
        // non-file `localUri` values on a network-share track classify as `.networkShare`.
        let hasLocalUri: Bool =
            if let localUri = song.localUri {
                !isShare || localUri.hasPrefix("file://") || localUri.hasPrefix("/")
            } else {
                false
            }

        if hasLocalUri
            || song.localPath != nil
            || isLocalFileReference(song.videoId)
            || savedFile != nil
            || stream?.origin == .local
            || stream?.url.isFileURL == true
        {
            return Evaluation(isEligible: false, reason: .localFile)
        }

        if isShare {
            return Evaluation(isEligible: false, reason: .networkShare)
        }

        if song.privateUploadOwner != nil {
            return Evaluation(isEligible: false, reason: .privateUpload)
        }

        guard let stream else {
            return Evaluation(isEligible: false, reason: .missingStream)
        }

        if SourcePlaylistLoader.handles(stream.url) {
            return Evaluation(isEligible: false, reason: .customResourceLoader)
        }

        let scheme = stream.url.scheme?.lowercased()
        guard scheme == "http" || scheme == "https" else {
            return Evaluation(isEligible: false, reason: .unsupportedScheme)
        }

        if !stream.headers.isEmpty || stream.url.user != nil || stream.url.password != nil {
            return Evaluation(isEligible: false, reason: .requiresHeaders)
        }

        if stream.isExpired(at: now) {
            return Evaluation(isEligible: false, reason: .expiredStream)
        }

        if !isSupportedMedia(stream) {
            return Evaluation(isEligible: false, reason: .unsupportedMediaType)
        }

        return Evaluation(isEligible: true, reason: nil)
    }

    private static let allowedMimeTypes: Set<String> = [
        "audio/mp4",
        "audio/m4a",
        "audio/x-m4a",
        "audio/mpeg",
        "audio/mp3",
        "audio/aac",
        "audio/aacp",
        "audio/flac",
        "audio/x-flac",
        "audio/ogg",
        "audio/opus",
        "audio/webm",
        "audio/wav",
        "audio/x-wav",
        "audio/wave",
        "application/x-mpegurl",
        "application/vnd.apple.mpegurl",
        "audio/mpegurl",
        "audio/x-mpegurl"
    ]

    private static let unsupportedExtensions: Set<String> = ["dsd", "dsf", "dff", "mpd"]
    private static let unsupportedCodecs: Set<String> = ["dsd", "dsf", "dff"]

    private static func isNetworkShare(_ song: Song, stream: ResolvedStream?) -> Bool {
        SmbConfig.isSmbId(song.videoId)
            || WebDavConfig.isWebDavId(song.videoId)
            || song.localUri.map(SmbConfig.isSmbUrl) == true
            || stream?.origin == .networkShare
    }

    /// Mirrors `PlaybackSourceFactory.localFileURL(of:)`'s `videoId` path check without forcing `@MainActor`.
    private static func isLocalFileReference(_ videoId: String) -> Bool {
        if videoId.hasPrefix("file://") { return URL(string: videoId) != nil }
        if videoId.hasPrefix("/") { return !URL(fileURLWithPath: videoId).path.isEmpty }
        return false
    }

    private static func isSupportedMedia(_ stream: ResolvedStream) -> Bool {
        if unsupportedExtensions.contains(stream.url.pathExtension.lowercased()) {
            return false
        }
        if let codec = stream.format.codec?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            unsupportedCodecs.contains(codec) || codec.hasPrefix("dsd")
        {
            return false
        }
        if let rawMime = stream.mimeType?.trimmingCharacters(in: .whitespacesAndNewlines), !rawMime.isEmpty {
            let lower = rawMime.lowercased()
            if lower.contains("dsd") || lower.contains("dsf") || lower.contains("dff") {
                return false
            }
            let base =
                lower.split(separator: ";", maxSplits: 1).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? lower
            return allowedMimeTypes.contains(base)
        }
        return true
    }
}

/// Public-only media payload passed to a remote receiver. Carries no HTTP headers, cookies, or tokens.
struct CastMediaPayload: Equatable, Sendable {
    let url: URL
    let title: String
    let artist: String
    let artworkURL: URL?
    let mimeType: String?
    let startPosition: TimeInterval
}

/// Transport seam for the disabled-by-default Cast feasibility experiment.
@MainActor
protocol CastReceiverTransport: AnyObject {
    func startDiscovery()
    func cancelDiscovery()
    func load(_ payload: CastMediaPayload, autoplay: Bool)
    func seek(to position: TimeInterval)
    func setPlaying(_ isPlaying: Bool)
    func disconnect()
}

/// Isolated single-deck prototype coordinating phone playback with a fake Cast receiver.
@MainActor
@Observable
final class CastPrototypeSession {
    @ObservationIgnored private let player: PlayerController
    @ObservationIgnored private let transport: any CastReceiverTransport
    let isEnabled: Bool
    @ObservationIgnored private let savedFile: (Song) -> SavedAudioFile?
    @ObservationIgnored private let resolveStream: (Song) -> ResolvedStream?
    @ObservationIgnored private let now: () -> Date

    private(set) var isDiscovering = false
    private(set) var isConnected = false
    private(set) var isRemotePlaying = false
    private(set) var remotePosition: TimeInterval = 0
    private(set) var lastUnavailableReason: ReceiverEligibility.RejectionReason?
    private(set) var activeReceiverName: String?

    init(
        player: PlayerController,
        transport: any CastReceiverTransport,
        isEnabled: Bool = ReceiverEligibility.featureEnabled,
        savedFile: @escaping (Song) -> SavedAudioFile? = { _ in nil },
        resolveStream: @escaping (Song) -> ResolvedStream?,
        now: @escaping () -> Date = Date.init
    ) {
        self.player = player
        self.transport = transport
        self.isEnabled = isEnabled
        self.savedFile = savedFile
        self.resolveStream = resolveStream
        self.now = now
    }

    func beginDiscovery() {
        guard isEnabled, !isDiscovering else { return }
        isDiscovering = true
        transport.startDiscovery()
    }

    func cancelDiscovery() {
        guard isEnabled, isDiscovering else { return }
        isDiscovering = false
        transport.cancelDiscovery()
    }

    func connect(receiverName: String) {
        guard isEnabled else { return }
        guard let song = player.currentSong else {
            lastUnavailableReason = .missingStream
            return
        }
        let stream = resolveStream(song)
        let evaluation = ReceiverEligibility.evaluate(
            song: song,
            stream: stream,
            savedFile: savedFile(song),
            now: now()
        )
        guard evaluation.isEligible, let stream else {
            lastUnavailableReason = evaluation.reason
            return
        }
        if isDiscovering {
            isDiscovering = false
            transport.cancelDiscovery()
        }
        let wasPlaying = isConnected ? isRemotePlaying : player.playWhenReady
        let position = isConnected ? max(0, remotePosition) : max(0, player.position)
        if isConnected {
            transport.disconnect()
        } else {
            player.pause()
        }
        let payload = makePayload(for: song, stream: stream, startPosition: position)
        transport.load(payload, autoplay: wasPlaying)
        isConnected = true
        isRemotePlaying = wasPlaying
        remotePosition = position
        activeReceiverName = receiverName
        lastUnavailableReason = nil
    }

    func seek(to position: TimeInterval) {
        guard isEnabled, isConnected else { return }
        let clamped = max(0, position)
        remotePosition = clamped
        transport.seek(to: clamped)
    }

    func setPlaying(_ isPlaying: Bool) {
        guard isEnabled, isConnected else { return }
        isRemotePlaying = isPlaying
        transport.setPlaying(isPlaying)
    }

    func advanceToNext() {
        guard isEnabled, isConnected else { return }
        guard player.next(), let song = player.currentSong else { return }
        let stream = resolveStream(song)
        let evaluation = ReceiverEligibility.evaluate(
            song: song,
            stream: stream,
            savedFile: savedFile(song),
            now: now()
        )
        guard evaluation.isEligible, let stream else {
            let wasRemotePlaying = isRemotePlaying
            isConnected = false
            isRemotePlaying = false
            remotePosition = 0
            activeReceiverName = nil
            lastUnavailableReason = evaluation.reason
            transport.disconnect()
            if wasRemotePlaying {
                player.play()
            } else {
                player.pause()
            }
            return
        }
        player.pause()
        remotePosition = 0
        lastUnavailableReason = nil
        let payload = makePayload(for: song, stream: stream, startPosition: 0)
        transport.load(payload, autoplay: isRemotePlaying)
    }

    func handleReceiverDisconnect() {
        guard isEnabled, isConnected else { return }
        let wasRemotePlaying = isRemotePlaying
        isConnected = false
        isRemotePlaying = false
        activeReceiverName = nil
        transport.disconnect()
        player.seek(to: remotePosition)
        if wasRemotePlaying {
            player.play()
        }
    }

    private func makePayload(for song: Song, stream: ResolvedStream, startPosition: TimeInterval) -> CastMediaPayload {
        let artworkURL = song.artworkURL(at: ArtworkSize.player).flatMap { url -> URL? in
            let scheme = url.scheme?.lowercased()
            guard scheme == "http" || scheme == "https", url.user == nil, url.password == nil else {
                return nil
            }
            return url
        }
        return CastMediaPayload(
            url: stream.url,
            title: song.title,
            artist: song.artist,
            artworkURL: artworkURL,
            mimeType: stream.mimeType,
            startPosition: max(0, startPosition)
        )
    }
}
